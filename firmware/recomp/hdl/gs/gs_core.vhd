-------------------------------------------------------------------------------
-- Title      : GS core: GIF stream to pixel writes, IMAGE transfers and texture mapping (PLAN M5f)
-- File       : gs_core.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Chain of the GS study. It joins gif_unpack, gs_vertex, gs_sprite, gs_sprite_uv, gs_tri, gs_tri_iip,
-- gs_tri_stq, gs_line, gs_addr, gs_pixel (gs_ptest, gs_ztest and gs_blend), gs_xfer and gs_texture
-- (gs_tex, gs_clut, gs_texfn and, for the bilinear filter, gs_texlin_addr and gs_texlin).
-- Input: one GIF quadword with its path in each clock if o_ready is '1'.
--   i_gif_reset is a GIF reset (one clock, i_valid is '0').
-- Output: memory writes of 32 bits with byte enable and nibble mask (write port with back pressure).
--   o_mem_nmask has one bit for each nibble. o_mem_be is the OR of the two nibble bits of each byte.
--   A memory with byte enables only must do a read-modify-write for a write that uses a part of a byte
--   (the 4-bit formats of an IMAGE transfer). Pixel writes use full bytes.
--   A pixel gives 0, 1 or 2 writes: the frame word and the Z word. An IMAGE transfer gives one write for each pixel.
-- Input from the memory: reads (read port with back pressure, the responses come in the order of the requests).
--   The readers are the destination of the alpha blend, DATE and the old Z word, the texels, and the CLUT load.
-- The chain draws POINT, LINE, LINESTRIP, SPRITE and TRIANGLE (also strips and fans), with Gouraud colour (IIP),
--   Z test and Z write, and with texture (TME) on SPRITE and TRIANGLE. It does the IMAGE transfer host to local.
-- Data flow:
--   1. gif_unpack gets the quadword. It gives up to 2 register writes or one IMAGE quadword in the next clock.
--   2. A FIFO of 16 entries keeps the register writes and the IMAGE quadwords in the order of the stream.
--      o_ready is '0' if the FIFO has more than 12 entries. A quadword that was accepted before can add 2
--      entries and the new quadword can add 2. Thus no entry is lost.
--   3. The core takes one entry from the FIFO and gives it to gs_vertex. The core
--      updates its register file with the same write: FRAME_1/2 (0x4C, 0x4D),
--      ZBUF_1/2 (0x4E, 0x4F), SCISSOR_1/2 (0x40, 0x41), FBA_1/2 (0x4A, 0x4B),
--      TEST_1/2 (0x47, 0x48), ALPHA_1/2 (0x42, 0x43), COLCLAMP (0x46), PABE (0x49),
--      SCANMSK (0x22), BITBLTBUF, TRXPOS, TRXREG (0x50 to 0x52), TEX1_1/2 (0x14, 0x15, bit 5 only).
--      The texture registers TEX0, TEX1, TEX2, CLAMP, TEXA and TEXCLUT go to the texture unit (see below).
--      The core takes no entry while a primitive is in progress (see rule 7), or in
--      the clock after a vertex write (the primitive record of gs_vertex comes in this clock).
--   4. If gs_vertex gives a primitive record, the core chooses the unit and starts it.
--      The context comes from CTXT of the record. The units are:
--      - gs_sprite: SPRITE (flat colour of vertex 1, Z of vertex 1).
--      - gs_tri: TRIANGLE with a flat colour and a flat Z (the same at all 3 vertices,
--        or ZTE = 0). It has no size limit.
--      - gs_tri_iip: TRIANGLE with Gouraud colour (IIP = 1 and different colours) or
--        with different Z values at the vertices (and ZTE = 1). The unit repeats the
--        float steps of the CPU GS. It has no size limit.
--      - gs_line: POINT, LINE and LINESTRIP (IIP = 0 and IIP = 1). The unit gives the Z of each pixel
--        (integer rule of the CPU GS with PS2_GS_TRI_FIXED). Flag 3 is not used.
--      - Textured SPRITE (TME = 1, nearest filter or bilinear filter): gs_sprite_uv gives x, y and the texture
--        coordinate (for the bilinear filter with FST also the floats s and t). The unit makes a table of s for
--        each x and a table of t for each y with the fp32 units, then it reads the tables (it has back pressure).
--      - Textured TRIANGLE: gs_tri_iip gives x, y, colour and Z (also for a flat colour). gs_tri_stq gives the
--        coordinate of each pixel with the fp32 units (latency 105 clocks, no back pressure, a credit of
--        TQ_DEPTH pixels). gs_tri_stq has no size limit (float edge rule, KNOWLEDGE K48a).
--   5. All pixel sources give (x, y, colour, Z) with back pressure. A register stage holds
--      the pixel. Two gs_addr units make the word address of the frame buffer
--      and of the Z buffer from x and y. The Z buffer has the width FBW of FRAME.
--   6. Issue stage: the core reads the old words that the pixel needs. The same rule
--      applies to all pixels of a primitive.
--      - The frame word is read for a blend that uses the destination, for DATE, for
--        a FBMSK that blocks used bits and for AFAIL RGB_ONLY.
--      - The Z word is read for ZTE = 1 with ZTST GEQUAL or GREATER.
--      - A pixel that needs both words makes 2 requests (frame first, then Z).
--      The latency from the accepted request to the response is 1 clock or more.
--      There is no back pressure for responses.
--      A pixel without a read goes directly to gs_pixel. gs_pixel takes 7 clocks. Its
--      result gives the frame write and the Z write. A FIFO of 32 writes keeps them until
--      the write port takes them (back pressure i_mem_ready). A credit rule allows only
--      pixels that find room in the FIFO.
--   7. Hazard rule: the core starts the next primitive and takes the next FIFO entry
--      only if all pixels of the last primitive are written. Thus a read of a
--      primitive sees all writes of the earlier primitives. A texture can be a frame
--      that an earlier primitive drew: the texel read also follows this rule. A pixel with the same
--      position as the pixel before (a line can do this) waits until all writes are done.
--      Pixels of a 16-bit format can share a word. Each write changes only its own
--      half word, thus there is no hazard.
-- Alpha test (TEST bit 0, ATE) is done for each pixel in gs_ptest. If the colour is flat and the
--   primitive has no texture, the core decides it for the primitive and removes primitives that
--   write nothing (AFAIL KEEP, or AFAIL ZB_ONLY without a Z write). They count as skipped.
-- IMAGE transfer (TRXDIR 0, host to local): the pop of a TRXDIR write gives BITBLTBUF, TRXPOS and TRXREG
--   to gs_xfer. An IMAGE quadword or a write of HWREG (0x54) goes to gs_xfer when it is at the head of the FIFO,
--   the pipeline is empty and gs_xfer is ready. The writes of gs_xfer go into a FIFO of 128 entries (gs_xfer has no
--   back pressure). A quadword goes in only if the FIFO has 64 entries or less. The write port gives the FIFO
--   priority. All other entries wait until gs_xfer has no write in the pipeline (7 clocks without an event) and the
--   FIFO is empty. TRXDIR 1 (local to host) and 2 (local to local) are not done: they set flag 7.
-- Texture: gs_texture (nearest filter, bilinear filter, all formats, CLUT) has a memory of fixed latency, the read
--   port of the core has a variable latency. The core solves this in two ways.
--   - Texel: the core has its own address unit (gs_tex) and gets the word of the texel in advance from the
--     texture cache gs_texc (PLAN M9c, see "Texture cache" below). Then it gives the sample and the word to
--     gs_texture, with the word delayed by 4 clocks. The unit gets the word at the clock where it needs it. The own
--     address unit of gs_texture gives the same address, its read is not used.
--   - Bilinear filter (TEX1 MMAG = 1): the core has a second address unit (gs_texlin_addr). It gives the 4 texel
--     addresses of a sample in one clock, and gs_texc gives the 4 words in one clock. The core gives the sample
--     to gs_texture and the 4 words with the delay wq(17): the unit needs the words after clock edge n + 16, if it
--     takes the sample at clock edge n. gs_texture takes one bilinear sample in each clock (PLAN M9f). The filter
--     mode changes only between two primitives. The FIFOs M2 and O have O_DEPTH entries for the samples in the unit.
--   - CLUT load: a second gs_clut (the shadow unit) gets the same writes of TEX0, TEX2 and TEXCLUT. It gives the
--     addresses of the load. The core reads all words, then it gives the write of TEX0 or TEX2 to gs_texture.
--     gs_texture loads the CLUT and gets the words with a latency of 1 clock. A TEXCLUT write goes to both units.
--   Texture cache (gs_texc, 32 sets of 4 lines of 16 words, a copy of the data for each lane): a quad that hits
--     needs no read of the memory. A miss reads the line (16 words) through the read port of the core, with the
--     priority above the pixel reads (the cache holds all quads during a fill). The overlap mode (p_ovl = '1')
--     uses line fills too: the word scoreboard holds a quad until its words have no open write, and the snoop
--     makes a line invalid or poisons its fill for each write. Coherence: gs_texc gets each write handshake of the write port of the
--     core (pixel writes and IMAGE writes) and makes the line invalid. With TEX_WUPD the write updates the bytes of
--     a valid line, and the line stays valid (gs_texc_store, generic WUPD). In the overlap mode the next pixel then
--     does not need a fill for the line of the last pixel. i_tc_inval (the writes of the other writers
--     of the memory: the host port and the memory clear of gs_top) makes all lines invalid. Proof: KNOWLEDGE K94.
--   Texel pipeline: see the comment at the label "Texel pipeline". It does one pixel in each clock if the memory
--   allows it. If the address range of the texture can overlap the part of the frame buffer or of the Z buffer
--   that the primitive can change (the pixel of the same primitive can be a texel, see "Overlap rule" below), the
--   word scoreboard keeps the order of the CPU GS (see "Word scoreboard" below).
-- Overlap rule (PLAN M9a, KNOWLEDGE K88). The core compares two sets of pages of 8 KiB (modulo 4 MiB):
--   - Texture pages: all pages that a texel read of the primitive can use. The rows and the columns of the texels
--     come from the wrap rule of gs_tex (CLAMP register). For a SPRITE with FST = 1 the coordinate before the wrap
--     is in floor(min(V0, V1) / 16) - b to floor(max(V0, V1) / 16) + b (b = 1 for the bilinear filter, else 0), the
--     same for U. For all other textured primitives the coordinate is not known (full range of the wrap mode).
--     REPEAT keeps a known range only if it is inside 0 to 2^TH - 1. REGION_CLAMP and REGION_REPEAT can give
--     coordinates above 2^TH - 1 (up to 1023). The pages come from the page size of TEX0 PSM (rule of gs_addr).
--   - Frame pages: the pages of the scissor rectangle (FRAME PSM, FBW). They count only if the primitive can
--     change a bit of the frame: FBMSK does not block all bits of the format (only for the 8 formats of gs_blend).
--   - Z pages: the pages of the scissor rectangle (ZBUF PSM, FBW). They count only if ZTE = 1 and ZMSK = 0.
--   The page ranges use the address wrap at 4 MiB. The proof of the rule is in KNOWLEDGE K92.
-- Word scoreboard (PLAN M9d, KNOWLEDGE K95). It is used only if the overlap rule is true (p_ovl = '1').
--   - S0 gives each item an entry of SB_N entries. Two own gs_addr units give the frame word address and the Z word
--     address of the pixel of the item. The entries are in the order of the items. S0 waits if all entries are used.
--   - The entry of an item becomes "armed" at the clock edge where the quad of the item leaves S1 of the texture
--     cache gs_texc (the quad has the 4 texel words of a bilinear item, or 1 word).
--   - The pixel of the item leaves gs_pixel with 0, 1 or 2 writes. The entry then gets a mark: the number of the
--     writes into the result FIFO up to this pixel. The entry is free when the write port took all these writes.
--   - The quad in S1 of gs_texc waits (i_go = '0') while a word of a lane of its mask is the frame word or the Z word
--     of an armed entry. The check uses registers: S1 can decide only if the quad was in S1 in the clock before and
--     did not leave in that clock. Thus a quad takes 2 clocks or more in S1 in this mode.
--   Thus a texel read of pixel N sees all writes of the pixels before N to its word, and no write of pixel N or of
--   a later pixel. This is the order of the CPU GS. The proof is in KNOWLEDGE K95. The snoop of gs_texc makes the
--   line of a write invalid before the entry of the write is free (KNOWLEDGE K94).
-- Second read lane (PLAN M9g). A pixel with a frame read and a Z read asks for the Z word on the lane in the clock
--   of its frame read. If the lane is ready, the pixel takes one clock of the read port and not two. The lane is
--   not used if the write port gives a write in this clock with the same low address bits (the read sees all
--   writes with an earlier handshake). The memory gives the lane response before the response of the frame word.
--   The FIFO z2 holds the lane responses until the frame word comes. Bit 106 of the FIFO pf marks these pixels.
-- Quad port (generic QUAD, PLAN_PERFORMANCE). A TRIANGLE without texture with a FRAME format of gs_blend and
--   a ZBUF format of gs_ztest goes to gs_tri_quad (4 gs_tri_iip lanes) and not to gs_tri or gs_tri_iip. The quads
--   (x, y even, mask, colour and Z of 4 pixels) go out on o_q_* with the registers of the context (o_q_frame to
--   o_q_colclamp). The quad unit (gs_quad_path) does the tests, the blend and the writes. The primitive is in
--   progress until gs_tri_quad is done and i_q_idle is '1'. Thus rule 7 applies to the quad primitives too.
--   i_q_hold = '1' (a write of the core is between the write port and the quad unit) holds the FIFO like a write in
--   the core. The texture cache does not see the quad writes: the next textured primitive after a quad primitive
--   clears the cache.
-- Sticky flags o_flags (the core does not support the feature if a flag is '1'):
--   0 primitive that is not supported (PRIM type 7),
--   1 TME with a point or a line: the core draws the primitive without texture,
--   2 FGE,
--   3 not used (gs_line gives the Z of each pixel of a line)
--   4 ZTE = 1 and a ZBUF format that is not PSMZ32, PSMZ24, PSMZ16 or PSMZ16S,
--   5 DATE (not used if DATE is allowed, see constant DATE_OK),
--   6 FRAME format that is not one of the 8 formats of gs_blend (for example PSMT8),
--   7 TRXDIR with XDIR 1 or 2 (no unit for the copy and the read back),
--   8 not used (always 0). It was the box limit of gs_tri_stq, which has no size limit now.
--   9 gs_texture shows that the filter mode changed with samples in its pipeline (an internal check, must not
--     happen),
--   10 the mismatch of the latency of gs_pixel (an internal check, must not happen),
--   11 gs_tri_iip gives o_over (the unit now gives '0' always).
-- Not used (as in gs_sprite): PRIM bit AA1, DTHE.
-- Counters: o_prims (all primitive records), o_sprites, o_tris and o_lines (started
-- primitives, o_lines counts points and lines), o_skipped (primitives that the alpha test removed),
-- o_reads (accepted read requests of all readers), o_tex_pix (textured pixels that reached the pixel path),
-- o_img_qw (IMAGE quadwords and HWREG writes that gs_xfer took), o_xfer_wr (writes of gs_xfer),
-- o_clut_ld (CLUT loads).
-- Performance counters (PLAN M9a, 32 bits, they wrap, i_reset sets them to zero): i_perf_sel selects one counter,
-- o_perf gives its value one clock later. 0 clocks, 1 clocks with o_idle = '0', 2 clocks with a textured primitive
-- with the overlap rule in progress, 3 texel items (pixels) with the overlap rule, 4 textured primitives with the
-- overlap rule, 5 textured primitives, 6 clocks with a write request and i_mem_ready = '0', 7 clocks with a read
-- request and i_rd_ready = '0', 8 accepted read requests, 9 accepted write requests, 10 pixels into the pixel path,
-- 11 texel items (pixels) into the texel pipeline, 12 clocks with a texel quad that waits for an armed entry of
-- the word scoreboard with the same word, 13 clocks with an item at S0 that waits because all entries of the word
-- scoreboard are used, 14 line fills of the texture cache gs_texc, 15 clocks with a quad in S1 of gs_texc that
-- does not leave.
--   TRI_COV = true: counter 6 is the clocks of gs_tri_iip in its scan state without a position from gs_tri_cov
--   (the coverage unit is the limit in these clocks). The write stall has then no counter.
--   PERF_CLASS = true (a measurement build): 3 clocks with a SPRITE without texture in progress, 4 clocks with a
--   textured SPRITE without the overlap rule, 5 clocks with a TRIANGLE without texture, 10 clocks with a textured
--   TRIANGLE without the overlap rule, 11 clocks with o_idle = '0' and no primitive in progress (input, setup, end
--   of the pipeline), 12 clocks with a pixel of a SPRITE without texture that waits at the issue stage, 13 clocks
--   with a pixel of any primitive that waits at the issue stage, 6 clocks with a write request and
--   i_mem_ready = '0'. "In progress" is src_busy = '1'.
--   PERF_CLASS = true and DUAL_WR = true: 6 clocks with a pixel that waits at the issue stage because the credit rule
--   is false (can_issue), 13 the same with the credit rule true and the same position as the last pixel (hz), 8 clocks
--   with a primitive in progress and no pixel at the issue stage, 9 pixels that the issue stage accepts, 12 clocks
--   with a handshake of the second write port. 7 stays (read request without a handshake).
--   PERF_CLASS = true, DUAL_WR = true and TTILE = true: 6 clocks with the tile triangle path in work (from the check
--   of gs_tile to its end), 7 clocks with a textured SPRITE with the overlap rule in progress, 12 line fills of the
--   two texture lanes of gs_ttile, 13 clocks with a sample that waits in a texture lane. 8 and 9 stay.
--   PERF_CLASS = true and TT_ZPRE = true: 2 clocks with the early Z test enabled (zp_en), 3 Z reads that the tile
--   read port took, 7 Z reads with a page miss, 14 Z read results, 15 records that the early Z test removed.
-- o_idle is '1' if nothing is in progress (no quadword in the unit, FIFO empty,
-- no primitive, no pixel in the pipeline, no CLUT load, no IMAGE write).
-- i_reset sets the register file to zero (as render_reset of the CPU GS).
-- i_reset must not come while a primitive is in progress.
-- Limits: the texel read of a pixel does not see the pixel writes of the same primitive if the texture pages
--   are outside the pages of the overlap rule. The rule uses upper bounds of the pages. If the rule is true, the
--   word scoreboard gives the order of the CPU GS. A primitive
--   with MIP levels (the CPU GS does not use them), fog or a TRXDIR other than 0 is not done.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.gs_vertex_pkg.all;

entity gs_core is
  generic (
    -- true: the bilinear filter uses the compact path of gs_texlin_q (20 clocks instead of 51, PLAN_PERFORMANCE).
    -- The samples go through the filter with their valid bit. No fixed delay of the core depends on its latency.
    TEX_COMPACT : boolean := false;
    LIN_FIXED   : boolean := false;  -- true: fixed point bilinear filter (PLAN D17, class R), 4 clocks
    SB_FAST     : boolean := false;  -- true: the scoreboard check ignores the entry that becomes free in this clock (1 clock less). Exact.
    PIX_SHORT   : boolean := false;  -- true: gs_pixel with 5 clocks (gs_blend with 3 clocks). Exact.
    LIN_SHORT   : boolean := false;  -- true: short texel decode and TFX stages of the bilinear path (gs_texture LIN_SHORT). Exact.
    LIN_FASTSUB : boolean := false;  -- true: integer path for u - 0.5 in the bilinear address unit of the core (6 clocks, not 16).
                                     -- Exact. Needs LIN_DIRECT (the texture unit then does not use its own address unit).
    LIN_DIRECT  : boolean := false;  -- true: the address unit of the core gives the fractions of a bilinear item to the
                                     -- texture unit. The words go with the item, not 17 clocks later. Exact.
    -- true: gs_tri_stq and gs_sprite_uv use the FAST fp32 units (gs_tri_stq 78 clocks instead of 105). The core
    -- uses the o_valid of the units, thus no fixed delay of the core depends on these latencies.
    FAST_FP     : boolean := false;
    -- true (PLAN_PERFORMANCE S1): gs_tri_iip gets the positions of the pixels from gs_tri_cov (8 scan positions in
    -- each clock). The pixels and their order are the same.
    TRI_COV     : boolean := false;
    -- true (PLAN_PERFORMANCE S5): gs_tri_dda replaces gs_tri_iip and gs_tri_stq. The attributes of a triangle follow
    -- the integer model of the CPU GS (PS2_GS_TRI_FIXED = 1). The pictures are not the pictures of the float model.
    TRI_FIXED   : boolean := false;
    -- true: the texture cache is gs_texc_hum (hit under miss, queue of TC_DEPTH requests, output in order).
    -- i_issue_safe: '1' if p_ovl = '0' (the primitive start waits for all earlier writes, and no pixel of the
    -- primitive writes a texture page). If p_ovl = '1', the cache takes a request only if it has no request, thus
    -- the order of the word scoreboard is the order of the blocking cache.
    TEX_HUM     : boolean := false;
    -- true: a core write into a valid line of the texture cache updates the line (gs_texc_store WUPD). false:
    -- the line becomes invalid. In the overlap mode the next texel read of the same line then needs a fill.
    TEX_WUPD    : boolean := true;
    -- > 0 (PLAN_PERFORMANCE G8): look ahead of the texture cache of the pixel path. A second read pointer walks the
    -- address FIFO up to TEX_LOOK quads before the cache. gs_texc (LOOK) fills a missing line of a later quad
    -- while the quads before it hit. The prefetch triggers of TEX_PREF are off then. See "Look ahead" at the cache.
    TEX_LOOK    : natural := 0;
    -- true (PLAN_PERFORMANCE S2): a fill of the texture cache is one line request of 16 words on the line port
    -- (o_tl_valid, line lane of gs_pcache), not 16 word reads on the read port. See "Line port" at the texture cache.
    -- Not with TEX_HUM.
    TEX_LINE    : boolean := false;
    -- true (PLAN_PERFORMANCE S4 part 2): gs_tile draws a SPRITE without texture in tiles of 8 pixels, if the frame
    -- format and the Z format have 32-bit words (see "Tile stage" in the architecture). Needs the tile port
    -- (the tile lane of gs_pcache).
    TILE        : boolean := false;
    -- true (PLAN_PERFORMANCE S5): a TRIANGLE with the bilinear filter goes as tiles through gs_ttile (2 texture
    -- lanes) to gs_tile (see "Tile triangle" in the architecture). Needs TILE, TRI_FIXED, TEX_LINE, LIN_FIXED,
    -- LIN_DIRECT, LIN_SHORT and LIN_FASTSUB.
    TTILE       : boolean := false;
    -- true (PLAN_PERFORMANCE S6): a SPRITE with texture goes through gs_tri_dda as a box with the three vertices
    -- (X0, Y0), (X1, Y0), (X1, Y1) (integer model of the CPU GS, PS2_GS_SPR_FIXED = 1). gs_sprite_uv is not used.
    -- With TTILE the bilinear sprite uses the tile triangle path. See "Sprite through gs_tri_dda" in the architecture.
    -- Needs TRI_FIXED.
    SPR_FIXED   : boolean := false;
    -- true (needs TTILE): a TRIANGLE without texture uses the tile path of gs_ttile (2 pixels in each clock).
    TT_NOTEX    : boolean := false;
    -- true (needs TTILE): a primitive with texture and the nearest filter uses the tile path of gs_ttile.
    TT_NEAR     : boolean := false;
    -- number of pixel paths (texture lanes) of gs_ttile: 2 or 4
    TT_LANES    : positive := 2;
    -- true (needs TTILE, PLAN_PERFORMANCE S9a): chain of tile triangles with the same context. See "Tile chain".
    CHAIN       : boolean := false;
    -- true (needs CHAIN and TRI_FIXED, PLAN_PERFORMANCE S9b): setup pipe of the tile chain. See "Setup pipe".
    TT_PIPE     : boolean := false;
    -- true (KNOWLEDGE K161): the overlap rule of a SPRITE uses the pages of the sprite rectangle (not of the scissor
    -- rectangle), and a 2D test of the rows and columns of the pages if the texture and the frame have the same grid.
    -- With SPR_FIXED, the own word rule also accepts a SPRITE that reads a shifted copy of its rectangle without an
    -- intersection (shifted rectangle rule, see the own word rule).
    OVL_RECT    : boolean := false;
    -- true (needs TTILE, TT_CT16, TT_NEAR and SPR_FIXED, KNOWLEDGE K256): a SPRITE that copies texels of a texture
    -- without CLUT one to one uses the copy mode of gs_tile (8 pixels in each tile, no texture lanes). See "Copy
    -- mode" at the tile triangle.
    TCOPY       : boolean := false;
    -- true (KNOWLEDGE K172): the texture cache of the pixel path loads the next line for nearest quads (prefetch,
    -- generic PREF of gs_texc). Not with TEX_HUM.
    TEX_PREF    : boolean := false;
    -- (needs TTILE, KNOWLEDGE K175): 2 ** TT_SET_BITS sets of 4 lines of 16 words in the cache of each texture lane
    TT_SET_BITS : natural range 2 to 7 := 5;
    -- true (needs TTILE, KNOWLEDGE K182): the tile path also takes a frame in PSMCT16 or PSMCT16S (each tile is one
    -- half of 8 words, see gs_tile). Example: the channel shuffle sprites of GoW2 (8 x 896 pixels, PSMCT16).
    TT_CT16     : boolean := false;
    -- true (needs TTILE, KNOWLEDGE K182): the cache of each texture lane loads the next line for nearest samples
    -- (generic PREF of gs_texc). A sprite that reads each texture line once (GoW2: 8 x 896) then does not wait for each fill.
    TT_PREF     : boolean := false;
    -- (needs TTILE, KNOWLEDGE K183): look ahead of each texture lane, up to TT_LOOK quads before its cache. 0 is off.
    TT_LOOK     : natural := 0;
    -- (needs TT_LOOK > 0): each texture lane loads the next lines of its cache into a line buffer of 2 lines.
    TT_SBUF     : boolean := false;
    -- true (KNOWLEDGE K188): gs_xfer writes 4 pixels in each clock for aligned PSMT4 transfers (generic GROUP4).
    XF_GROUP    : boolean := false;
    -- true (needs TTILE, KNOWLEDGE K196): the checks of gs_tile for a textured SPRITE in the tile path use the
    -- sprite rectangle (in tiles) clipped to SCISSOR, not the full SCISSOR area. See "Tile area of a sprite".
    TT_SBOX     : boolean := false;
    -- true (needs TRI_FIXED, KNOWLEDGE K200): the faster setup of gs_tri_dda (generic SU_FAST, about 24 clocks).
    TT_SUFAST   : boolean := false;
    -- true (needs TT_PIPE, KNOWLEDGE K200): a second gs_tri_cov in gs_tri_dda for the queued triangle (generic COV2).
    TT_COV2     : boolean := false;
    -- true (KNOWLEDGE K266): gs_tri_cov scans in each tile line only the columns of the triangle (generic SPAN).
    TT_SPAN     : boolean := false;
    -- true (needs CHAIN, PLAN_PERFORMANCE G-S1, KNOWLEDGE K232): a PRIM write with the value of PRIM does not end a
    -- tile chain. See "Tile chain".
    CH_PRIM     : boolean := false;
    -- true (needs TILE, PLAN_PERFORMANCE G-S2, KNOWLEDGE K233): gs_xfer writes an aligned PSMCT32 transfer through
    -- the tile port, 4 pixels in each clock (generic TILE32 of gs_xfer). See "IMAGE transfer".
    XF_TILE     : boolean := false;
    -- Faster tile chain (needs CHAIN and TT_PIPE, KNOWLEDGE K239). The value is a sum of:
    --   1: gs_ttile loads the copy of the planes after stage 4 of gs_dda_eval (generic CP_EARLY of gs_ttile)
    --   2: the decision of a triangle of a chain needs 4 clocks, not 7 (see "decision counter")
    --   4: the core takes vertex writes also while a triangle waits in the setup pipe (see ch_ok)
    CH_FAST     : natural range 0 to 7 := 0;
    -- true (needs CHAIN, TT_PIPE and TTILE, KNOWLEDGE K263): early Z test of each tile record in gs_ttile (generic
    -- ZPRE). gs_ttile reads the Z tiles through the tile read port when gs_tile does not use it. See "Early Z test".
    TT_ZPRE     : boolean := false;
    TT_ZPART    : boolean := false;
    -- structure of the read request of gs_tile, the same decisions for 0 to 2 (M14-T1)
    TILE_RQ     : natural range 0 to 2 := 0;
    -- simulation only (needs TTILE): file name of the probe T trace, "" is no trace. See "Probe T".
    PROBE_T     : string := "";
    -- simulation only: file name of the probe P trace (one line for each primitive), "" is no trace. See "Probe P".
    PROBE_P     : string := "";
    -- true: 8 performance counters have another meaning (exclusive clocks of each kind of primitive, see the header)
    PERF_CLASS  : boolean := false;
    -- true (PLAN_PERFORMANCE S4): the second write port (o_mem2_valid) gives the Z word of a pixel in the clock of
    -- its frame word. See "Second write port" at the result FIFO.
    DUAL_WR     : boolean := false;
    TC_DEPTH    : positive := 8;
    -- true: a TRIANGLE without texture goes as 2 x 2 quads (gs_tri_quad) to the quad port (gs_quad_path in gs_top),
    -- see "Quad port" in the header.
    QUAD        : boolean := false;
    -- true (with QUAD): a bilinear TRIANGLE with texture also goes as quads (gs_tri_qtex). false: the old path
    -- draws it (gs_tri_qtex needs about 146000 LUTs).
    QTEX        : boolean := true
  );
  port (
    clk          : in  std_logic;
    i_reset      : in  std_logic;
    -- GIF input
    i_valid      : in  std_logic;
    o_ready      : out std_logic;
    i_path       : in  std_logic_vector(1 downto 0);
    i_data       : in  std_logic_vector(127 downto 0);
    i_gif_reset  : in  std_logic;
    -- memory write port (32-bit words)
    o_mem_valid  : out std_logic;
    i_mem_ready  : in  std_logic;
    o_mem_addr   : out std_logic_vector(19 downto 0);
    o_mem_be     : out std_logic_vector(3 downto 0);
    o_mem_nmask  : out std_logic_vector(7 downto 0);
    o_mem_data   : out std_logic_vector(31 downto 0);
    o_mem_z      : out std_logic;                        -- the word of the write port is a Z word of a pixel
    -- second memory write port (DUAL_WR): the Z word of the pixel whose frame word is on the write port
    o_mem2_valid : out std_logic;
    i_mem2_ready : in  std_logic := '0';                 -- '1' only in a clock with a handshake of the write port
    o_mem2_addr  : out std_logic_vector(19 downto 0);
    o_mem2_be    : out std_logic_vector(3 downto 0);
    o_mem2_nmask : out std_logic_vector(7 downto 0);
    o_mem2_data  : out std_logic_vector(31 downto 0);
    -- memory read port (32-bit words): request with back pressure, response in order
    o_rd_valid   : out std_logic;
    i_rd_ready   : in  std_logic;
    o_rd_addr    : out std_logic_vector(19 downto 0);
    i_rd_valid   : in  std_logic;
    i_rd_data    : in  std_logic_vector(31 downto 0);
    -- second read lane for the Z word (PLAN M9g, see "Second read lane" in the header)
    o_rd2_valid  : out std_logic;
    o_rd2_addr   : out std_logic_vector(19 downto 0);
    i_rd2_ready  : in  std_logic := '0';
    i_rd2_valid  : in  std_logic := '0';
    i_rd2_data   : in  std_logic_vector(31 downto 0) := (others => '0');
    -- texture cache: '1' for each write of another writer of the memory (host port, memory clear)
    i_tc_inval   : in  std_logic := '0';
    -- status
    o_idle       : out std_logic;
    o_img_valid  : out std_logic;
    o_flags      : out std_logic_vector(15 downto 0);
    o_prims      : out unsigned(31 downto 0);
    o_sprites    : out unsigned(31 downto 0);
    o_tris       : out unsigned(31 downto 0);
    o_lines      : out unsigned(31 downto 0);
    o_skipped    : out unsigned(31 downto 0);
    o_reads      : out unsigned(31 downto 0);
    o_tex_pix    : out unsigned(31 downto 0);
    o_img_qw     : out unsigned(31 downto 0);
    o_xfer_wr    : out unsigned(31 downto 0);
    o_clut_ld    : out unsigned(31 downto 0);
    -- performance counters: select, value one clock later
    i_perf_sel   : in  std_logic_vector(3 downto 0) := (others => '0');
    o_perf       : out unsigned(31 downto 0);
    -- quad port (QUAD = true, see "Quad port" in the header)
    o_q_valid    : out std_logic;
    i_q_ready    : in  std_logic := '0';
    o_q_x, o_q_y : out std_logic_vector(10 downto 0);
    o_q_mask     : out std_logic_vector(3 downto 0);
    o_q_rgba     : out std_logic_vector(127 downto 0);
    o_q_z        : out std_logic_vector(127 downto 0);
    o_q_frame    : out std_logic_vector(63 downto 0);   -- registers of the context of the primitive
    o_q_zbuf     : out std_logic_vector(63 downto 0);
    o_q_test     : out std_logic_vector(63 downto 0);
    o_q_alpha    : out std_logic_vector(63 downto 0);
    o_q_abe      : out std_logic;
    o_q_pabe     : out std_logic;
    o_q_fba      : out std_logic;
    o_q_colclamp : out std_logic;
    i_q_idle     : in  std_logic := '1';                -- '1': no quad in the quad unit
    i_q_hold     : in  std_logic := '0';                -- '1': a write of the core is not yet at the quad unit
    -- texture port of the quad unit (gs_quad_path i_t_*, TLINE = true) for gs_tri_qtex
    o_t_valid    : out std_logic;
    o_t_addr     : out std_logic_vector(19 downto 0);
    i_t_ready    : in  std_logic := '0';
    i_t_rsp      : in  std_logic := '0';
    i_t_data     : in  std_logic_vector(31 downto 0) := (others => '0');
    i_t_line     : in  std_logic_vector(511 downto 0) := (others => '0');
    -- line port of the texture cache (TEX_LINE = true): the line lane of gs_pcache
    o_tl_valid   : out std_logic;
    o_tl_addr    : out std_logic_vector(19 downto 0);
    i_tl_ready   : in  std_logic := '0';
    i_tl_rsp     : in  std_logic := '0';                -- the 16 words are on i_tl_data
    i_tl_miss    : in  std_logic := '0';                -- no data: the core reads one word, then asks again
    i_tl_data    : in  std_logic_vector(511 downto 0) := (others => '0');
    -- tile port (TILE = true): the tile lane of gs_pcache (8 words in each clock, see gs_tile)
    i_ti_quiet   : in  std_logic := '0';
    o_tir_valid  : out std_logic;
    o_tir_sel    : out std_logic;
    o_tir_sel2   : out std_logic;                          -- '1': the third page register of gs_pcache (TT_ZPRE)
    o_tir_addr   : out std_logic_vector(16 downto 0);
    o_tir_addr2  : out std_logic_vector(16 downto 0);   -- address of a request with o_tir_sel2 = '1' (TT_ZPRE)
    i_tir_ready  : in  std_logic := '0';
    i_tir_miss   : in  std_logic := '0';
    i_tir_rvalid : in  std_logic := '0';
    i_tir_rdata  : in  std_logic_vector(255 downto 0) := (others => '0');
    o_tiw_valid  : out std_logic;
    o_tiw_sel    : out std_logic;
    o_tiw_addr   : out std_logic_vector(16 downto 0);
    o_tiw_data   : out std_logic_vector(255 downto 0);
    o_tiw_be     : out std_logic_vector(31 downto 0);
    i_tiw_ready  : in  std_logic := '0';
    i_tiw_miss   : in  std_logic := '0';
    o_ti_tiles   : out std_logic_vector(31 downto 0);
    o_ti_pixels  : out std_logic_vector(31 downto 0)
  );
end entity gs_core;

architecture rtl of gs_core is

  constant DEPTH      : natural := 16;
  constant READY_MAX  : natural := 12;
  constant MAXF       : natural := 16;   -- pixels between the issue stage and the result FIFO
  constant RES_DEPTH  : natural := 32;   -- entries of the result FIFO
  function pix_lat_f return natural is
  begin
    if PIX_SHORT then return 5; else return 7; end if;
  end function;
  constant PIX_LAT    : natural := pix_lat_f;   -- latency of gs_pixel
  constant DATE_OK    : boolean := true; -- '1': DATE is supported (flag 5 stays 0)
  constant XF_DEPTH   : natural := 128;  -- entries of the FIFO of the IMAGE transfer writes
  constant XF_ROOM    : natural := 64;   -- an IMAGE quadword goes in only if the FIFO has at most this many entries
  constant TQ_DEPTH   : natural := 128;  -- pixels of a textured triangle between gs_tri_iip and the texture stage (the latency
                                         -- of gs_tri_stq is 105 clocks: 128 gives one pixel in each clock)
  constant PCMAX      : natural := 24;   -- items between S0 and the texture unit
  constant OD         : natural := 12;   -- items between the texture unit and the pixel path (the unit has 8 stages)
  constant O_DEPTH    : natural := 128;  -- entries of the FIFOs M2 and O
  constant OD_LIN     : natural := 120;  -- the same for the bilinear filter (about 80 stages, one sample in each clock)
  constant PC_LIN     : natural := 24;   -- items between S0 and the texture unit for the bilinear filter
  constant WDEL_N     : natural := 17;   -- delay of the words for the bilinear filter (16 + the memory latency of 1)
  constant SB_N       : natural := 32;   -- entries of the word scoreboard (items from S0 until their writes are done)

  -- FIFO of the register writes: two banks of half the depth (even and odd entries), one write port for each bank,
  -- thus the synthesis uses distributed RAM (K43). Entry k is in bank k mod 2 at the index k / 2.
  -- Bit 72: IMAGE quadword. Bits 75 to 73 are flags of the register number, made at the write (K43, timing): 73 write of
  -- HWREG (to gs_xfer), 74 register of the texture unit, 75 write of TEX0 or TEX2 (CLUT load).
  type fifo_t is array (0 to DEPTH / 2 - 1) of std_logic_vector(75 downto 0);
  type img_fifo_t is array (0 to DEPTH - 1) of std_logic_vector(127 downto 0);
  type reg64_2_t is array (0 to 1) of std_logic_vector(63 downto 0);
  -- pixel in the read phase: colour, Z, frame word address, bit 1 of the frame byte address,
  -- Z word address, bit 1 of the Z byte address
  type pf_fifo_t is array (0 to MAXF - 1) of std_logic_vector(106 downto 0);
  type z2_fifo_t is array (0 to MAXF - 1) of std_logic_vector(31 downto 0);
  type adr_dly_t is array (1 to PIX_LAT) of std_logic_vector(19 downto 0);
  -- result: word address (20), nibble mask (8), data (32)
  -- result FIFO: two banks in the same way
  type res_fifo_t is array (0 to RES_DEPTH / 2 - 1) of std_logic_vector(61 downto 0);   -- bit 60: Z word, bit 61: Z word with the address of its frame word
  type xf_fifo_t is array (0 to XF_DEPTH - 1) of std_logic_vector(59 downto 0);
  type kind_t is (K_SPR, K_TRI, K_IIP, K_LIN, K_TSP, K_TTR, K_QTR, K_QTT);
  -- Overlap rule: page geometry of a format (rule of gs_addr): log2 of the page width and of the page height,
  -- pages in a row = BW / 2 for PSMT8 and PSMT4 (half), else BW (at least 1 for both)
  type ovl_geo_t is record
    pwl  : natural range 6 to 7;
    phl  : natural range 5 to 7;
    half : boolean;
  end record;
  -- range of a texel coordinate on one axis after the wrap
  type ovl_cr_t is record
    lo, hi : natural range 0 to 1023;
  end record;
  -- performance counters
  type perf_arr_t is array (0 to 15) of unsigned(31 downto 0);
  -- word scoreboard: word addresses and marks of the entries
  type sb_adr_t is array (0 to SB_N - 1) of std_logic_vector(19 downto 0);
  type sb_mk_t  is array (0 to SB_N - 1) of unsigned(7 downto 0);
  -- textured pixel in the triangle path: x, y, colour, Z (86 bits) and the coordinates (64 bits)
  type pi_fifo_t is array (0 to TQ_DEPTH - 1) of std_logic_vector(85 downto 0);
  type tq_fifo_t is array (0 to TQ_DEPTH - 1) of std_logic_vector(149 downto 0);
  type cl_addr_t is array (0 to 255) of std_logic_vector(19 downto 0);
  type cl_data_t is array (0 to 255) of std_logic_vector(31 downto 0);
  type cf_t is (CF_IDLE, CF_DEC, CF_COLLECT, CF_FETCH, CF_SENDB, CF_WAITB);
  -- texel pipeline: item (x, y, colour, Z, coordinate b, coordinate a), address, word, position (x, y, Z), result pixel
  type m1_fifo_t is array (0 to 31) of std_logic_vector(149 downto 0);
  type aq_fifo_t is array (0 to 31) of std_logic_vector(79 downto 0);    -- quad: 4 word addresses
  type w_fifo_t  is array (0 to 31) of std_logic_vector(127 downto 0);   -- quad: 4 words
  type lq_fifo_t is array (0 to 31) of std_logic_vector(75 downto 0);    -- bilinear item: fx, fy, low address bits, nibble bits
  type m2_fifo_t is array (0 to O_DEPTH - 1) of std_logic_vector(53 downto 0);
  type o_fifo_t  is array (0 to O_DEPTH - 1) of std_logic_vector(85 downto 0);
  type tg_fifo_t is array (0 to 63) of std_logic;
  type wdel_t    is array (1 to 4) of std_logic_vector(31 downto 0);
  type wq_t      is array (1 to WDEL_N) of std_logic_vector(127 downto 0);

  -- gif_unpack
  signal u_w0_valid  : std_logic;
  signal u_w0_reg    : std_logic_vector(7 downto 0);
  signal u_w0_data   : std_logic_vector(63 downto 0);
  signal u_w1_valid  : std_logic;
  signal u_w1_reg    : std_logic_vector(7 downto 0);
  signal u_w1_data   : std_logic_vector(63 downto 0);
  signal u_img_valid : std_logic;
  signal u_img_data  : std_logic_vector(127 downto 0);
  signal in_valid_d  : std_logic := '0';
  signal in_accept   : std_logic;

  -- FIFO of register writes
  signal fifo_b0     : fifo_t := (others => (others => '0'));
  signal fifo_b1     : fifo_t := (others => (others => '0'));
  signal fifo_head   : std_logic_vector(75 downto 0);
  signal push0_v     : std_logic;
  signal push1_v     : std_logic;
  signal push0_d     : std_logic_vector(75 downto 0);
  signal push1_d     : std_logic_vector(75 downto 0);
  signal wr_odd      : std_logic;
  signal wr_half     : natural range 0 to DEPTH / 2 - 1;
  signal fb0_we      : std_logic;
  signal fb1_we      : std_logic;
  signal fb0_d       : std_logic_vector(75 downto 0);
  signal fb1_d       : std_logic_vector(75 downto 0);
  signal fb0_a       : natural range 0 to DEPTH / 2 - 1;
  signal wr_ptr      : natural range 0 to DEPTH - 1 := 0;
  signal rd_ptr      : natural range 0 to DEPTH - 1 := 0;
  signal count       : natural range 0 to DEPTH := 0;
  signal pop         : std_logic;
  signal pop_reg     : std_logic_vector(7 downto 0);
  signal pop_data    : std_logic_vector(63 downto 0);
  signal pend        : std_logic := '0';

  -- gs_vertex
  signal v_valid     : std_logic;
  signal v_prim      : gs_prim_t;

  -- register file
  signal frame_r     : reg64_2_t := (others => (others => '0'));
  signal zbuf_r      : reg64_2_t := (others => (others => '0'));
  signal scissor_r   : reg64_2_t := (others => (others => '0'));
  signal test_r      : reg64_2_t := (others => (others => '0'));
  signal alpha_r     : reg64_2_t := (others => (others => '0'));
  signal fba_r       : std_logic_vector(1 downto 0) := "00";
  signal scanmsk_r   : std_logic_vector(1 downto 0) := "00";
  signal colclamp_r  : std_logic := '0';
  signal pabe_r      : std_logic := '0';

  -- primitive start (values of the record)
  signal ctx         : natural range 0 to 1;
  signal frame_sel   : std_logic_vector(63 downto 0);
  signal scissor_sel : std_logic_vector(63 downto 0);
  signal test_sel    : std_logic_vector(63 downto 0);
  signal zbuf_sel    : std_logic_vector(63 downto 0);
  signal flat_rgba   : std_logic_vector(31 downto 0);
  signal flat_z      : std_logic_vector(31 downto 0);
  signal a_pass      : std_logic;
  signal skip        : std_logic;
  signal is_sprite   : std_logic;
  signal is_tri      : std_logic;
  signal is_line     : std_logic;
  signal col_flat    : std_logic;
  signal z_flat      : std_logic;
  signal use_iip     : std_logic;
  signal zte_sel     : std_logic;
  signal start_any   : std_logic;
  signal s_start     : std_logic;
  signal t_start     : std_logic;
  signal ti_start    : std_logic;
  -- quad port
  signal q_use       : std_logic;                     -- the primitive goes to the quad port
  signal tq_start    : std_logic;
  signal tq_busy     : std_logic;
  signal q_busy      : std_logic;
  signal q_hold_s    : std_logic;
  signal q_dirty     : std_logic := '0';              -- the quad unit wrote since the last cache clear
  signal q_inv       : std_logic;
  signal ttq_sel     : std_logic;
  signal q_sdif      : std_logic;
  signal tc_inval_c  : std_logic;
  -- textured quad triangles (gs_tri_qtex)
  signal qt_c, qt_new, qt_old, qt_pend : std_logic;
  signal qt_cnt      : natural range 0 to 7 := 0;
  signal texa_r      : std_logic_vector(63 downto 0) := (others => '0');
  signal tqo_valid, tqo_ready : std_logic;
  signal tqo_x, tqo_y : std_logic_vector(10 downto 0);
  signal tqo_mask    : std_logic_vector(3 downto 0);
  signal tqo_rgba, tqo_z : std_logic_vector(127 downto 0);
  signal qx_ordy, qx_valid, qx_busy, qx_inval : std_logic;
  signal qx_x, qx_y  : std_logic_vector(10 downto 0);
  signal qx_mask     : std_logic_vector(3 downto 0);
  signal qx_rgba, qx_z : std_logic_vector(127 downto 0);
  signal qx_dirty    : std_logic := '1';              -- the caches of gs_tri_qtex can have old lines
  signal qx_sig, q_sig : std_logic_vector(191 downto 0) := (others => '0');
  signal l_start     : std_logic;
  signal nf_c        : std_logic;
  signal nz_c        : std_logic;
  signal zfmt_ok     : std_logic;
  signal xyz0, xyz1, xyz2 : std_logic_vector(63 downto 0);
  signal l_xyz1      : std_logic_vector(63 downto 0);
  signal l_rgbaq     : std_logic_vector(63 downto 0);

  -- values of the current primitive (latched at the start, the register file does not change)
  signal pctx        : natural range 0 to 1 := 0;
  signal pk          : kind_t := K_SPR;
  signal p_rgba      : std_logic_vector(31 downto 0) := (others => '0');
  signal p_z         : std_logic_vector(31 downto 0) := (others => '0');
  signal p_abe       : std_logic := '0';
  signal p_nf        : std_logic := '0';   -- the primitive reads the frame word
  signal p_nz        : std_logic := '0';   -- the primitive reads the Z word
  signal p_frame     : std_logic_vector(63 downto 0);
  signal p_zbuf      : std_logic_vector(63 downto 0);
  signal p_test      : std_logic_vector(63 downto 0);
  signal p_alpha     : std_logic_vector(63 downto 0);
  signal p_fba       : std_logic;

  -- pixel sources
  signal s_busy      : std_logic;
  signal s_done      : std_logic;
  signal s_unsup     : std_logic;
  -- tile stage
  signal tle_en_c     : std_logic;
  signal tle_rect_v   : std_logic;
  signal tle_x0, tle_x1, tle_y0, tle_y1 : std_logic_vector(10 downto 0);
  signal tle_rej      : std_logic;
  signal tle_done     : std_logic;
  signal tle_busy     : std_logic;
  -- early Z test (TT_ZPRE): the tile read port of gs_tile and of gs_ttile
  signal tle_live, tl_tr_v, tl_tr_sel, tl_tr_miss, tl_tr_rv : std_logic;
  signal tl_tr_addr   : std_logic_vector(16 downto 0);
  signal zr_v, zr_go, zr_rdy, zr_miss, zr_rv, zp_en, ln_zrej : std_logic;
  signal zr_addr      : std_logic_vector(16 downto 0);
  signal tle_ld_v     : std_logic;
  -- tile triangle (TTILE)
  type tt_st_t is (TT_IDLE, TT_CHK, TT_RUN, TT_CW, TT_CPC, TT_CPY);
  signal tt_st        : tt_st_t := TT_IDLE;
  signal tt_cnt       : natural range 0 to 7 := 0;
  signal tt_c, tt_dec, tt_tstart, tt_fire_t, tt_fire_p, tt_pend : std_logic;
  -- tile chain (CHAIN)
  signal tt_fire_c, tt_cp, ch_end, pop_ch, hd_vert, src_nt, ln_empty, ln_cwait : std_logic;
  -- setup pipe (TT_PIPE)
  signal tt_pre, d_swap, d_qok, ln_pnew, src_np, ch_ok : std_logic;
  signal tt_qs        : std_logic := '0';   -- a triangle waits in the setup pipe of gs_tri_dda
  constant CHF_COPY   : boolean := CHAIN and CH_FAST mod 2 = 1;
  constant CHF_DEC    : boolean := CHAIN and (CH_FAST / 2) mod 2 = 1;
  constant CHF_POP    : boolean := TT_PIPE and (CH_FAST / 4) mod 2 = 1;
  signal pr_step      : std_logic;          -- probe T: a scan step of gs_tri_cov
  -- empty box of a tile triangle (PLAN_PERFORMANCE K): pipeline stages 1 to 4
  type te_c3_t is array (0 to 2) of signed(19 downto 0);
  signal te_x, te_y   : te_c3_t := (others => (others => '0'));
  signal te_s         : std_logic_vector(43 downto 0) := (others => '0');
  signal te_s2        : std_logic_vector(43 downto 0) := (others => '0');
  signal te_s3        : std_logic_vector(43 downto 0) := (others => '0');
  signal te_minx, te_maxx, te_miny, te_maxy : signed(19 downto 0) := (others => '0');
  signal te_cminx, te_cmaxx, te_cminy, te_cmaxy : signed(19 downto 0) := (others => '0');
  signal te_tri       : std_logic_vector(1 to 3) := (others => '0');
  signal te_spr       : std_logic_vector(1 to 3) := (others => '0');
  signal te_rminx, te_rmaxx, te_rminy, te_rmaxy : signed(19 downto 0) := (others => '0');
  signal tt_ax0, tt_ax1, tt_ay0, tt_ay1 : std_logic_vector(10 downto 0) := (others => '0');
  signal tt_empty     : std_logic := '0';
  -- sprite through gs_tri_dda (SPR_FIXED)
  signal spf_c, spm   : std_logic;
  signal dg_r         : std_logic := '0';
  signal own_r        : std_logic;
  type s18_3_t is array (0 to 2) of signed(17 downto 0);
  signal w1_x, w1_y, w1_cu, w1_cv : s18_3_t := (others => (others => '0'));
  signal w1_xlim, w1_ylim : signed(17 downto 0) := (others => '0');
  signal w1_ok        : std_logic := '0';
  -- shifted rectangle rule (OVL_RECT): the pixel rectangle of the SPRITE (exact) and the simple conditions
  signal w1_sok       : std_logic := '0';
  signal w1_xl, w1_xh, w1_yl, w1_yh : signed(17 downto 0) := (others => '0');
  signal w_own        : std_logic_vector(2 to 5) := (others => '0');
  -- copy mode (TCOPY): the simple conditions, the result pipeline, the texel shift and the pixel rectangle
  signal w1_cok       : std_logic := '0';
  signal w1_clin      : std_logic := '0';                      -- copy mode: the primitive has the bilinear filter
  signal w_cpy        : std_logic_vector(2 to 5) := (others => '0');
  signal p_cpy        : std_logic := '0';
  signal cy_sx, cy_sy : std_logic_vector(10 downto 0) := (others => '0');
  signal cy_x0, cy_x1, cy_y0, cy_y1 : std_logic_vector(10 downto 0) := (others => '0');
  signal cy_ne        : std_logic := '0';
  signal cy_go        : std_logic;
  signal p_nfo        : std_logic := '1';                      -- the primitive reads the frame for a cause other than FBMSK
  signal ovl_fin      : std_logic;
  signal d_diag       : std_logic;
  signal p_spr        : std_logic := '0';
  signal ln_ev_fill, ln_ev_wait : std_logic_vector(TT_LANES - 1 downto 0);
  signal dv_xyz0, dv_xyz1, dv_xyz2 : std_logic_vector(63 downto 0);
  signal dv_c0, dv_c1, dv_c2       : std_logic_vector(31 downto 0);
  signal dv_st0, dv_st1, dv_st2    : std_logic_vector(63 downto 0);
  signal dv_q0, dv_q1, dv_q2       : std_logic_vector(31 downto 0);
  signal dv_uv0, dv_uv1, dv_uv2    : std_logic_vector(31 downto 0);
  signal dv_iip       : std_logic;
  signal tt_fin       : std_logic := '0';
  signal tle_acc      : std_logic;
  signal tle_start    : std_logic;
  signal tle_sx0, tle_sx1, tle_sy0, tle_sy1 : std_logic_vector(10 downto 0);
  signal tile_quiet   : std_logic;
  signal ld_out       : natural range 0 to 7 := 0;
  signal dtr_valid, dtr_ready : std_logic;
  signal dtr_x, dtr_y : std_logic_vector(10 downto 0);
  signal dtr_mask     : std_logic_vector(7 downto 0);
  signal dpl_o, dpl_dx, dpl_dy : std_logic_vector(415 downto 0);
  signal d_minx, d_miny : std_logic_vector(10 downto 0);
  signal d_fst        : std_logic;
  signal d_twc, d_thc : std_logic_vector(3 downto 0);
  signal xt_valid, xt_ready, xt_end : std_logic;
  signal xt_x, xt_y   : std_logic_vector(10 downto 0);
  signal xt_mask      : std_logic_vector(7 downto 0);
  signal xt_rgba, xt_z : std_logic_vector(255 downto 0);
  signal ln_ready, ln_mvalid : std_logic_vector(TT_LANES - 1 downto 0);
  signal ln_clut      : std_logic;
  -- inputs of the texture lanes, one clock after the inputs of the texture unit of the core
  signal lq_we, lq_clut, lq_mvalid, lq_waitb : std_logic := '0';
  signal lq_addr      : std_logic_vector(7 downto 0) := (others => '0');
  signal lq_data      : std_logic_vector(63 downto 0) := (others => '0');
  signal lq_mdata     : std_logic_vector(31 downto 0) := (others => '0');
  signal ln_fl_valid, ln_fl_ready, ln_fl_rsp : std_logic_vector(TT_LANES - 1 downto 0);
  signal ln_fl_addr   : std_logic_vector(20 * TT_LANES - 1 downto 0);
  signal ln_inval     : std_logic;
  signal tiw_hs       : std_logic;
  signal tc_w2_valid  : std_logic;
  signal tc_w2_addr   : std_logic_vector(19 downto 0);
  signal fq_valid     : std_logic;
  signal fq_addr      : std_logic_vector(19 downto 0);
  signal fq_sel       : natural range 0 to TT_LANES := 0;
  signal fq_m, fq_own : std_logic_vector(TT_LANES downto 0) := (others => '0');   -- bit 0: the cache of the core, bit k + 1: lane k
  signal fq_acc       : std_logic;
  signal tl_rsp_any   : std_logic;
  signal tle_ld_addr  : std_logic_vector(19 downto 0);
  signal tle_ld_rdy   : std_logic;
  signal tle_ld_rsp   : std_logic;
  signal s_valid     : std_logic;
  signal s_x, s_y    : std_logic_vector(10 downto 0);
  function b2sl(b : boolean) return std_logic is
  begin
    if b then return '1'; else return '0'; end if;
  end function;
  constant C_TRI_FIXED : std_logic := b2sl(TRI_FIXED);
  signal prim_sh     : std_logic_vector(10 downto 0) := (others => '0');
  signal tl_tw_valid, tl_tw_sel : std_logic;
  signal tl_tw_addr  : std_logic_vector(16 downto 0);
  signal tl_tw_data  : std_logic_vector(255 downto 0);
  signal tl_tw_be    : std_logic_vector(31 downto 0);
  signal x_tw_valid, x_tw_go, x_tw_rdy, x_tw_busy : std_logic;
  signal x_tw_addr   : std_logic_vector(16 downto 0);
  signal x_tw_data   : std_logic_vector(255 downto 0);
  signal x_tw_be     : std_logic_vector(31 downto 0);
  signal xt_run      : std_logic := '0';               -- tile writes of gs_xfer may go (no word write before)
  signal xt_dirty    : std_logic := '0';               -- a tile write of gs_xfer can still be in gs_pcache
  signal hd_peq, hd_chw : std_logic;
  signal t_busy_i    : std_logic;
  signal t_done      : std_logic;
  signal tri_valid   : std_logic;
  signal tri_x, tri_y : std_logic_vector(10 downto 0);
  signal ti_busy     : std_logic;
  signal ti_done     : std_logic;
  signal ti_over     : std_logic;
  signal ti_valid    : std_logic;
  signal ti_x, ti_y  : std_logic_vector(10 downto 0);
  signal ti_rgba     : std_logic_vector(31 downto 0);
  signal ti_z        : std_logic_vector(31 downto 0);
  signal l_busy      : std_logic;
  signal l_done      : std_logic;
  signal l_valid     : std_logic;
  signal l_x, l_y    : std_logic_vector(10 downto 0);
  signal l_rgba      : std_logic_vector(31 downto 0);
  signal l_z         : std_logic_vector(31 downto 0);
  signal src_valid   : std_logic;
  signal src_x, src_y : std_logic_vector(10 downto 0);
  signal src_rgba    : std_logic_vector(31 downto 0);
  signal src_z       : std_logic_vector(31 downto 0);
  signal src_busy    : std_logic;
  signal src_ready   : std_logic;

  -- output stage with the address units
  signal to_valid    : std_logic := '0';
  signal to_x        : std_logic_vector(10 downto 0) := (others => '0');
  signal to_y        : std_logic_vector(10 downto 0) := (others => '0');
  signal to_rgba     : std_logic_vector(31 downto 0) := (others => '0');
  signal to_z        : std_logic_vector(31 downto 0) := (others => '0');
  signal t_stall     : std_logic;
  -- skid register in front of the output stage: src_ready is a register value (timing)
  signal sk_v        : std_logic := '0';
  signal sk_x, sk_y  : std_logic_vector(10 downto 0) := (others => '0');
  signal sk_rgba     : std_logic_vector(31 downto 0) := (others => '0');
  signal sk_z        : std_logic_vector(31 downto 0) := (others => '0');
  signal in_valid    : std_logic;
  signal in_x, in_y  : std_logic_vector(10 downto 0);
  signal in_rgba     : std_logic_vector(31 downto 0);
  signal in_z        : std_logic_vector(31 downto 0);
  signal ta_x        : std_logic_vector(10 downto 0);
  signal ta_y        : std_logic_vector(10 downto 0);
  signal ta_valid    : std_logic;
  signal ta_en       : std_logic;
  signal o_mem_data_i  : std_logic_vector(31 downto 0);
  signal o_mem_nmask_i : std_logic_vector(7 downto 0);
  signal ta_addr     : std_logic_vector(21 downto 0);
  signal ta_nibble   : std_logic;
  signal ta_size     : std_logic_vector(1 downto 0);
  signal tz_valid    : std_logic;
  signal tz_addr     : std_logic_vector(21 downto 0);
  signal tz_nibble   : std_logic;
  signal tz_size     : std_logic_vector(1 downto 0);

  -- issue stage
  signal pix_ready   : std_logic;
  signal can_issue   : std_logic;
  signal hz          : std_logic;
  signal start_ok    : std_logic;
  signal gate        : std_logic;
  signal reads       : std_logic;
  signal two         : std_logic;
  signal req_z       : std_logic;
  signal last_req    : std_logic;
  signal rd_ok       : std_logic;
  signal accept      : std_logic;
  signal start_px    : std_logic;
  signal rd_phase    : std_logic := '0';
  signal rd2_take    : std_logic;
  signal o_mem_valid_i : std_logic;
  signal o_mem_addr_i  : std_logic_vector(19 downto 0);
  signal z2_fifo     : z2_fifo_t := (others => (others => '0'));
  signal z2_wr       : natural range 0 to MAXF - 1 := 0;
  signal z2_rd       : natural range 0 to MAXF - 1 := 0;
  signal inflight    : natural range 0 to MAXF := 0;
  signal last_v      : std_logic := '0';
  signal last_x      : std_logic_vector(10 downto 0) := (others => '0');
  signal last_y      : std_logic_vector(10 downto 0) := (others => '0');
  signal n_reads     : unsigned(31 downto 0) := (others => '0');

  -- pixels that wait for the read responses
  signal pf_fifo     : pf_fifo_t := (others => (others => '0'));
  signal pf_wr       : natural range 0 to MAXF - 1 := 0;
  signal pf_rd       : natural range 0 to MAXF - 1 := 0;
  signal pf_head     : std_logic_vector(106 downto 0);
  signal rsp_second  : std_logic := '0';
  signal rsp_hold    : std_logic_vector(31 downto 0) := (others => '0');
  signal fire        : std_logic;

  -- gs_pixel and the delay of the addresses
  signal px_valid    : std_logic;
  signal px_rgba     : std_logic_vector(31 downto 0);
  signal px_z        : std_logic_vector(31 downto 0);
  signal px_fw       : std_logic_vector(19 downto 0);
  signal px_zw       : std_logic_vector(19 downto 0);
  signal px_fsel     : std_logic;
  signal px_zsel     : std_logic;
  signal px_old_fb   : std_logic_vector(31 downto 0);
  signal px_old_z    : std_logic_vector(31 downto 0);
  signal po_valid    : std_logic;
  signal po_fb_we    : std_logic;
  signal po_fb_data  : std_logic_vector(31 downto 0);
  signal po_fb_be    : std_logic_vector(3 downto 0);
  signal po_z_we     : std_logic;
  signal po_z_data   : std_logic_vector(31 downto 0);
  signal po_z_be     : std_logic_vector(3 downto 0);
  signal dly_valid   : std_logic_vector(1 to PIX_LAT) := (others => '0');
  signal dly_fw      : adr_dly_t := (others => (others => '0'));
  signal dly_zw      : adr_dly_t := (others => (others => '0'));

  -- result FIFO and write port
  signal res_b0      : res_fifo_t := (others => (others => '0'));
  signal res_b1      : res_fifo_t := (others => (others => '0'));
  signal res_head    : std_logic_vector(61 downto 0);
  signal rp0_v       : std_logic;
  signal rp1_v       : std_logic;
  signal rp0_d       : std_logic_vector(61 downto 0);
  signal rp1_d       : std_logic_vector(61 downto 0);
  signal res_odd     : std_logic;
  signal res_half    : natural range 0 to RES_DEPTH / 2 - 1;
  signal rb0_we      : std_logic;
  signal rb1_we      : std_logic;
  signal rb0_d       : std_logic_vector(61 downto 0);
  signal rb1_d       : std_logic_vector(61 downto 0);
  signal rb0_a       : natural range 0 to RES_DEPTH / 2 - 1;
  signal res_wr      : natural range 0 to RES_DEPTH - 1 := 0;
  signal res_rd      : natural range 0 to RES_DEPTH - 1 := 0;
  signal res_count   : natural range 0 to RES_DEPTH := 0;
  signal res_pop     : std_logic;
  signal rp1_same    : std_logic;
  signal res_next    : std_logic_vector(61 downto 0);              -- the entry after the head
  signal res2_v      : std_logic;                                  -- request of the second write port
  signal res2_pop    : std_logic;
  signal res_data    : std_logic_vector(31 downto 0);
  signal res_nm      : std_logic_vector(7 downto 0);
  signal res_addr    : std_logic_vector(19 downto 0);

  -- IMAGE transfer (gs_xfer) and the registers of the transfer
  signal img_fifo    : img_fifo_t := (others => (others => '0'));
  signal hd_img      : std_logic;
  signal hd_hw       : std_logic;
  signal hd_feed     : std_logic;
  signal hd_tex      : std_logic;
  signal hd_clutwr   : std_logic;
  signal pop_r       : std_logic;
  signal quiet       : std_logic;
  signal pop_reg_ok  : std_logic;
  signal pop_feed_ok : std_logic;
  signal tex_gate    : std_logic;
  signal bltbuf_r    : std_logic_vector(63 downto 0) := (others => '0');
  signal trxpos_r    : std_logic_vector(63 downto 0) := (others => '0');
  signal trxreg_r    : std_logic_vector(63 downto 0) := (others => '0');
  signal x_we        : std_logic;
  signal x_ready     : std_logic;
  signal x_data      : std_logic_vector(127 downto 0);
  signal x_wv        : std_logic;
  signal x_waddr     : std_logic_vector(19 downto 0);
  signal x_wdata     : std_logic_vector(31 downto 0);
  signal x_wmask     : std_logic_vector(7 downto 0);
  signal xf_fifo     : xf_fifo_t := (others => (others => '0'));
  signal xf_wr       : natural range 0 to XF_DEPTH - 1 := 0;
  signal xf_rd       : natural range 0 to XF_DEPTH - 1 := 0;
  signal xf_count    : natural range 0 to XF_DEPTH := 0;
  signal xf_any      : std_logic := '0';               -- register: the transfer FIFO has data (short path to rd2_take)
  signal xf_pop      : std_logic;
  signal xq          : natural range 0 to 7 := 7;
  signal xf_quiet    : std_logic;
  signal xf_head     : std_logic_vector(59 downto 0);
  signal n_img_qw    : unsigned(31 downto 0) := (others => '0');
  signal n_xfer_wr   : unsigned(31 downto 0) := (others => '0');

  -- texture registers, texture unit (gs_texture) and the CLUT load (shadow gs_clut)
  signal tex1_mmag   : std_logic_vector(1 downto 0) := "00";
  signal b_ready     : std_logic;
  signal b_we        : std_logic;
  signal b_addr      : std_logic_vector(7 downto 0);
  signal b_data      : std_logic_vector(63 downto 0);
  signal b_mvalid    : std_logic;
  signal b_maddr     : std_logic_vector(19 downto 0);
  signal b_mdata     : std_logic_vector(31 downto 0);
  signal bs_valid    : std_logic;
  signal b_ov        : std_logic;
  signal b_r         : std_logic_vector(7 downto 0);
  signal b_g         : std_logic_vector(7 downto 0);
  signal b_b         : std_logic_vector(7 downto 0);
  signal b_a         : std_logic_vector(7 downto 0);
  signal a_ready     : std_logic;
  signal a_dec_valid : std_logic;
  signal a_dec_load  : std_logic;
  signal a_done      : std_logic;
  signal a_mvalid    : std_logic;
  signal a_maddr     : std_logic_vector(19 downto 0);
  signal a_tex0_we   : std_logic;
  signal a_tex2_we   : std_logic;
  signal a_clut_we   : std_logic;
  signal cf          : cf_t := CF_IDLE;
  signal cf_reg      : std_logic_vector(7 downto 0) := (others => '0');
  signal cf_data     : std_logic_vector(63 downto 0) := (others => '0');
  signal cl_addr     : cl_addr_t := (others => (others => '0'));
  -- The table stays in LUT RAM. A block RAM puts the read address on the
  -- longest path of the design.
  attribute ram_style : string;
  attribute ram_style of cl_addr : signal is "distributed";
  signal cl_data     : cl_data_t := (others => (others => '0'));
  signal cl_n        : natural range 0 to 256 := 0;
  signal cl_k        : natural range 0 to 256 := 0;
  signal cl_m        : natural range 0 to 256 := 0;
  signal cl_kb       : natural range 0 to 256 := 0;
  signal bdat_r      : std_logic_vector(31 downto 0) := (others => '0');
  signal cf_send     : std_logic;
  signal cf_rd       : std_logic;
  signal n_clut_ld   : unsigned(31 downto 0) := (others => '0');

  -- textured primitives: start signals, sources, texel stage
  signal tme_c       : std_logic;
  signal tex_ok_c    : std_logic;
  signal ts_start    : std_logic;
  signal tt_start    : std_logic;
  signal ts_busy     : std_logic;
  signal ts_done     : std_logic;
  signal ts_valid    : std_logic;
  signal ts_ready    : std_logic;
  signal ts_x, ts_y  : std_logic_vector(10 downto 0);
  signal ts_u, ts_v  : std_logic_vector(15 downto 0);
  signal ts_s, ts_t  : std_logic_vector(31 downto 0);
  signal ts_sf, ts_tf : std_logic_vector(31 downto 0);
  signal stq_ready   : std_logic;
  signal stq_ov      : std_logic;
  signal stq_u, stq_v : std_logic_vector(15 downto 0);
  signal stq_s, stq_t : std_logic_vector(31 downto 0);
  signal stq_sf, stq_tf : std_logic_vector(31 downto 0);
  signal tq_ok       : std_logic;
  signal ti_xfer     : std_logic;
  signal ti_ready    : std_logic;
  signal ttr_sel     : std_logic;
  signal pi_fifo     : pi_fifo_t := (others => (others => '0'));
  signal pi_wr       : natural range 0 to TQ_DEPTH - 1 := 0;
  signal pi_rd       : natural range 0 to TQ_DEPTH - 1 := 0;
  signal tq_fifo     : tq_fifo_t := (others => (others => '0'));
  signal tq_wr       : natural range 0 to TQ_DEPTH - 1 := 0;
  signal tq_rd       : natural range 0 to TQ_DEPTH - 1 := 0;
  signal tq_count    : natural range 0 to TQ_DEPTH := 0;
  signal tq_cnt      : natural range 0 to TQ_DEPTH := 0;
  signal tq_head     : std_logic_vector(149 downto 0);
  signal p_fst       : std_logic := '0';
  signal p_lin       : std_logic := '0';   -- the primitive uses the bilinear filter (TEX1 MMAG of its context)
  signal lin_c       : std_logic;
  -- texel pipeline
  signal tex0_a      : reg64_2_t := (others => (others => '0'));   -- TEX0 and CLAMP for the address unit
  signal clamp_a     : reg64_2_t := (others => (others => '0'));
  signal p_ovl       : std_logic := '0';
  signal tex0_p      : std_logic_vector(63 downto 0);
  signal clamp_p     : std_logic_vector(63 downto 0);
  signal s0_ok       : std_logic;
  signal s0_valid    : std_logic;
  signal s0_go       : std_logic;
  signal s0_item     : std_logic_vector(149 downto 0);
  signal pc          : natural range 0 to 32 := 0;
  signal oc          : natural range 0 to O_DEPTH := 0;
  signal m1_fifo     : m1_fifo_t := (others => (others => '0'));
  signal m1_wr       : natural range 0 to 31 := 0;
  signal m1_rd       : natural range 0 to 31 := 0;
  signal m1_head     : std_logic_vector(149 downto 0);
  signal ax_valid    : std_logic;
  signal ax_addr     : std_logic_vector(21 downto 0);
  signal al_valid    : std_logic;
  signal al_addr     : std_logic_vector(21 downto 0);
  signal ad_valid    : std_logic;
  signal ad_addr     : std_logic_vector(21 downto 0);
  signal od_lim      : natural range 0 to O_DEPTH;
  signal pc_lim      : natural range 0 to 24;
  signal b_mix       : std_logic;
  signal aq_fifo     : aq_fifo_t := (others => (others => '0'));
  signal aq_wr       : natural range 0 to 31 := 0;
  signal aq_rd       : natural range 0 to 31 := 0;
  signal aq_count    : natural range 0 to 32 := 0;
  signal tg_fifo     : tg_fifo_t := (others => '0');
  signal tg_wr       : natural range 0 to 63 := 0;
  signal tg_rd       : natural range 0 to 63 := 0;
  signal tg_count    : natural range 0 to 64 := 0;
  signal tg_head     : std_logic;
  signal tex_rsp     : std_logic;
  signal w_fifo      : w_fifo_t := (others => (others => '0'));
  signal w_wr        : natural range 0 to 31 := 0;
  signal w_rd        : natural range 0 to 31 := 0;
  signal w_count     : natural range 0 to 32 := 0;
  signal wdel        : wdel_t := (others => (others => '0'));
  signal wq          : wq_t := (others => (others => '0'));
  signal b_mquad     : std_logic_vector(127 downto 0);
  signal al_fx       : std_logic_vector(31 downto 0);
  signal al_fy       : std_logic_vector(31 downto 0);
  signal al_nib      : std_logic_vector(3 downto 0);
  signal lq_fifo     : lq_fifo_t := (others => (others => '0'));
  signal lq_wr       : natural range 0 to 31 := 0;
  signal lq_rd       : natural range 0 to 31 := 0;
  signal lq_head     : std_logic_vector(75 downto 0);
  -- texture cache (gs_texc): quad of the bilinear address unit, cache ports, the 3 last words of a bilinear quad
  signal al_q        : std_logic_vector(87 downto 0);
  signal tc_take     : std_logic;
  signal tc_ready    : std_logic;
  signal tc_mask     : std_logic_vector(3 downto 0);
  -- look ahead of the texture cache (TEX_LOOK)
  signal tl_v        : std_logic := '0';
  signal tl_a        : std_logic_vector(79 downto 0) := (others => '0');
  signal tl_ptr      : natural range 0 to 31 := 0;
  signal tl_pos      : natural range 0 to 32 := 0;
  signal tl_take     : std_logic;
  signal tl_tk       : std_logic := '0';
  signal tc_go       : std_logic;
  signal tc_valid    : std_logic;
  signal tc_data     : std_logic_vector(127 downto 0);
  signal tc_rd_valid : std_logic;
  signal tc_rd_addr  : std_logic_vector(19 downto 0);
  signal tc_rd_ok    : std_logic;
  signal tc_wr       : std_logic;
  signal tc_ev       : std_logic_vector(3 downto 0);
  signal tc_qa       : std_logic_vector(79 downto 0) := (others => '0');   -- copy of the quad in S1 of gs_texc
  signal tc_qm       : std_logic_vector(3 downto 0) := (others => '0');
  signal inj         : std_logic;
  signal m2_fifo     : m2_fifo_t := (others => (others => '0'));
  signal m2_wr       : natural range 0 to O_DEPTH - 1 := 0;
  signal m2_rd       : natural range 0 to O_DEPTH - 1 := 0;
  signal o_fifo      : o_fifo_t := (others => (others => '0'));
  signal o_wr        : natural range 0 to O_DEPTH - 1 := 0;
  signal o_rd        : natural range 0 to O_DEPTH - 1 := 0;
  signal o_count     : natural range 0 to O_DEPTH := 0;
  signal o_head      : std_logic_vector(85 downto 0);
  -- overlap rule: stage 1 (values of the primitive record and of its context)
  signal o1_tex      : std_logic := '0';                           -- textured primitive
  signal o1_known    : std_logic := '0';                           -- SPRITE with FST: the UV range is known
  signal o1_lin      : std_logic := '0';
  signal o1_u0       : unsigned(13 downto 0) := (others => '0');
  signal o1_u1       : unsigned(13 downto 0) := (others => '0');
  signal o1_v0       : unsigned(13 downto 0) := (others => '0');
  signal o1_v1       : unsigned(13 downto 0) := (others => '0');
  signal o1_tex0     : std_logic_vector(63 downto 0) := (others => '0');
  signal o1_clamp    : std_logic_vector(63 downto 0) := (others => '0');
  signal o1_frame    : std_logic_vector(63 downto 0) := (others => '0');
  signal o1_zbuf     : std_logic_vector(63 downto 0) := (others => '0');
  signal o1_scis     : std_logic_vector(63 downto 0) := (others => '0');
  -- SPRITE: the pixel rectangle (X and Y minus XYOFFSET, floor of the 12.4 values). o1_srok = '0': not known.
  signal o1_srok     : std_logic := '0';
  signal o1_sxl, o1_sxh, o1_syl, o1_syh : natural range 0 to 2047 := 0;
  signal o1_zte      : std_logic := '0';
  -- stage 2: coordinate ranges before the wrap, decoded fields, page rows and columns of the scissor rectangle
  signal o2_tex      : std_logic := '0';
  signal o2_known    : std_logic := '0';
  signal o2_ulo      : integer range -1 to 1024 := 0;
  signal o2_uhi      : integer range -1 to 1024 := 0;
  signal o2_vlo      : integer range -1 to 1024 := 0;
  signal o2_vhi      : integer range -1 to 1024 := 0;
  signal o2_wms      : std_logic_vector(1 downto 0) := "00";
  signal o2_wmt      : std_logic_vector(1 downto 0) := "00";
  signal o2_minu     : unsigned(9 downto 0) := (others => '0');
  signal o2_maxu     : unsigned(9 downto 0) := (others => '0');
  signal o2_minv     : unsigned(9 downto 0) := (others => '0');
  signal o2_maxv     : unsigned(9 downto 0) := (others => '0');
  signal o2_tw       : natural range 0 to 10 := 0;
  signal o2_th       : natural range 0 to 10 := 0;
  signal o2_tpwl     : natural range 6 to 7 := 6;
  signal o2_tphl     : natural range 5 to 7 := 5;
  signal o2_tpr      : natural range 1 to 63 := 1;
  signal o2_tbase    : unsigned(8 downto 0) := (others => '0');
  signal o2_toff     : natural range 0 to 1 := 0;
  signal o2_fwr      : std_logic := '0';
  signal o2_zwr      : std_logic := '0';
  signal o2_frlo     : natural range 0 to 63 := 0;
  signal o2_frhi     : natural range 0 to 63 := 0;
  signal o2_fclo     : natural range 0 to 31 := 0;
  signal o2_fchi     : natural range 0 to 31 := 0;
  signal o2_fpr      : natural range 1 to 63 := 1;
  signal o2_zrlo     : natural range 0 to 63 := 0;
  signal o2_zrhi     : natural range 0 to 63 := 0;
  signal o2_zclo     : natural range 0 to 31 := 0;
  signal o2_zchi     : natural range 0 to 31 := 0;
  signal o2_zpr      : natural range 1 to 63 := 1;
  signal o2_fbase    : unsigned(8 downto 0) := (others => '0');
  signal o2_fpwl     : natural range 6 to 7 := 6;
  signal o2_fphl     : natural range 5 to 7 := 5;
  signal o2_zbase    : unsigned(8 downto 0) := (others => '0');
  -- stage 3: texel ranges after the wrap, page numbers of the frame and the Z rectangle
  signal o3_tex      : std_logic := '0';
  signal o3_u        : ovl_cr_t := (lo => 0, hi => 0);
  signal o3_v        : ovl_cr_t := (lo => 0, hi => 0);
  signal o3_tpwl     : natural range 6 to 7 := 6;
  signal o3_tphl     : natural range 5 to 7 := 5;
  signal o3_tpr      : natural range 1 to 63 := 1;
  signal o3_tbase    : unsigned(8 downto 0) := (others => '0');
  signal o3_toff     : natural range 0 to 1 := 0;
  signal o3_fwr      : std_logic := '0';
  signal o3_zwr      : std_logic := '0';
  signal o3_fpglo    : natural range 0 to 4095 := 0;
  signal o3_fpghi    : natural range 0 to 4095 := 0;
  signal o3_zpglo    : natural range 0 to 4095 := 0;
  signal o3_zpghi    : natural range 0 to 4095 := 0;
  signal o3_fbase    : unsigned(8 downto 0) := (others => '0');
  -- the rows and columns of pages for the 2D test (see ovl_res)
  signal o3_frlo, o3_frhi, o3_fclo, o3_fchi : natural range 0 to 63 := 0;
  signal o3_fpr      : natural range 1 to 63 := 1;
  signal o3_fpwl     : natural range 6 to 7 := 6;
  signal o3_fphl     : natural range 5 to 7 := 5;
  signal o3_zbase    : unsigned(8 downto 0) := (others => '0');
  -- stage 4: page numbers of the texture, first page and number of pages of the frame and the Z rectangle
  signal o4_tex      : std_logic := '0';
  signal o4_tpglo    : natural range 0 to 4095 := 0;
  signal o4_tpghi    : natural range 0 to 4095 := 0;
  signal o4_tbase    : unsigned(8 downto 0) := (others => '0');
  signal o4_toff     : natural range 0 to 1 := 0;
  signal o4_fwr      : std_logic := '0';
  signal o4_zwr      : std_logic := '0';
  signal o4_fpg      : unsigned(8 downto 0) := (others => '0');
  signal o4_fnp      : natural range 0 to 512 := 0;
  signal o4_zpg      : unsigned(8 downto 0) := (others => '0');
  signal o4_znp      : natural range 0 to 512 := 0;
  signal o4_trlo, o4_trhi, o4_tclo, o4_tchi : natural range 0 to 63 := 0;
  signal o4_frlo, o4_frhi, o4_fclo, o4_fchi : natural range 0 to 63 := 0;
  signal o4_grid     : std_logic := '0';
  signal o4_tpr      : natural range 1 to 63 := 1;   -- the texture and the frame have the same page grid
  -- stage 5: first page and number of pages of the texture
  signal o5_tex      : std_logic := '0';
  signal o5_tpg      : unsigned(8 downto 0) := (others => '0');
  signal o5_tnp      : natural range 0 to 512 := 0;
  signal o5_fwr      : std_logic := '0';
  signal o5_zwr      : std_logic := '0';
  signal o5_fpg      : unsigned(8 downto 0) := (others => '0');
  signal o5_fnp      : natural range 0 to 512 := 0;
  signal o5_zpg      : unsigned(8 downto 0) := (others => '0');
  signal o5_znp      : natural range 0 to 512 := 0;
  signal o5_grid     : std_logic := '0';
  signal o5_hit2     : std_logic := '0';   -- 2D test: the rows and the columns of the pages intersect
  signal ovl_res     : std_logic;                                  -- result of the rule (stage 5)
  signal ovl_w       : std_logic_vector(0 to 4) := (others => '0'); -- the overlap of a new primitive is not ready
  signal p_ovt       : std_logic := '0';                           -- textured primitive with the overlap rule
  -- performance counters
  signal perf_c      : perf_arr_t := (others => (others => '0'));
  -- events of the texture caches for the counters, one register stage (the counters are not on a cache path)
  signal pe_lnw, pe_tcf, pe_tcw : std_logic := '0';
  signal ti_starve   : std_logic;      -- gs_tri_iip waits for a position of gs_tri_cov (TRI_COV)
  signal perf_q      : unsigned(31 downto 0) := (others => '0');
  -- word scoreboard (PLAN M9d)
  signal sb_fw       : sb_adr_t := (others => (others => '0'));   -- frame word address of the pixel of the item
  signal sb_zw       : sb_adr_t := (others => (others => '0'));   -- Z word address of the pixel of the item
  signal sb_mk       : sb_mk_t := (others => (others => '0'));    -- mark: result FIFO writes up to this pixel
  signal sb_arm      : std_logic_vector(0 to SB_N - 1) := (others => '0');   -- the quad of the item left S1 of gs_texc
  signal sb_free_now : std_logic;
  signal sb_done     : std_logic_vector(0 to SB_N - 1) := (others => '0');   -- the pixel left gs_pixel (mark valid)
  signal sb_wr       : natural range 0 to SB_N - 1 := 0;          -- next entry for S0
  signal sb_wi       : natural range 0 to SB_N - 1 := 0;          -- entry of the item of the clock before
  signal sb_ck       : natural range 0 to SB_N - 1 := 0;          -- entry of the item of the next quad that leaves S1
  signal sb_po       : natural range 0 to SB_N - 1 := 0;          -- entry of the next pixel out of gs_pixel
  signal sb_rt       : natural range 0 to SB_N - 1 := 0;          -- oldest used entry
  signal sb_cnt      : natural range 0 to SB_N := 0;              -- used entries
  signal sb_pn       : natural range 0 to SB_N := 0;              -- used entries without a mark
  signal sb_push_d   : std_logic := '0';                          -- S0 took an item in the clock before
  signal sb_full     : std_logic;
  signal sb_alloc    : std_logic;
  signal sb_tx_go    : std_logic;                                 -- a quad leaves S1 of gs_texc
  signal sb_hit      : std_logic;
  signal sb_hit_q    : std_logic := '1';
  signal sb_chk_q    : std_logic := '0';
  signal sb_ok       : std_logic;
  signal sb_res_in   : unsigned(7 downto 0) := (others => '0');   -- writes into the result FIFO (modulo 256)
  signal sb_res_out  : unsigned(7 downto 0) := (others => '0');   -- writes that the write port took (modulo 256)
  signal sa_addr     : std_logic_vector(21 downto 0);
  signal sz_addr     : std_logic_vector(21 downto 0);
  function tex_fw (line : boolean) return positive is
  begin
    if line then return 16; end if;
    return 1;
  end function;
  signal tx_rd       : std_logic;
  signal tx_addr     : std_logic_vector(19 downto 0);
  signal tc_rsp      : std_logic;
  type tl_state_t is (TL_IDLE, TL_WAIT, TL_TOUCH, TL_TWAIT, TL_REQ);
  signal tl_st       : tl_state_t := TL_IDLE;
  signal tl_addr     : std_logic_vector(19 downto 0) := (others => '0');
  signal tx_out_v    : std_logic;
  signal tex_busy    : std_logic;
  signal n_tex_pix   : unsigned(31 downto 0) := (others => '0');
  signal n_reads_x   : unsigned(31 downto 0) := (others => '0');
  signal d_rd_valid  : std_logic;
  signal d_rd_addr   : std_logic_vector(19 downto 0);
  signal rd_valid_d  : std_logic;
  signal cf_in_fetch : std_logic;
  signal pctx_sl     : std_logic;

  signal flags       : std_logic_vector(15 downto 0) := (others => '0');
  signal n_prims     : unsigned(31 downto 0) := (others => '0');
  signal n_sprites   : unsigned(31 downto 0) := (others => '0');
  signal n_tris      : unsigned(31 downto 0) := (others => '0');
  signal n_lines     : unsigned(31 downto 0) := (others => '0');
  signal n_skipped   : unsigned(31 downto 0) := (others => '0');

  -- Alpha test with the alpha of the primitive (ATST and AREF of TEST)
  function alpha_pass(test : std_logic_vector(63 downto 0); a : unsigned(7 downto 0)) return std_logic is
    variable aref : unsigned(7 downto 0);
    variable r    : boolean;
  begin
    aref := unsigned(test(11 downto 4));
    case test(3 downto 1) is
      when "000"  => r := false;
      when "001"  => r := true;
      when "010"  => r := a < aref;
      when "011"  => r := a <= aref;
      when "100"  => r := a = aref;
      when "101"  => r := a >= aref;
      when "110"  => r := a > aref;
      when others => r := a /= aref;
    end case;
    if r then
      return '1';
    end if;
    return '0';
  end function;

  -- Overlap rule (see the header). Page geometry of a format, the same rule as gs_addr.
  function ovl_geo(psm : std_logic_vector(5 downto 0)) return ovl_geo_t is
  begin
    case psm is
      when "000010" | "001010" | "110010" | "111010" => return (pwl => 6, phl => 6, half => false);   -- 16 bits
      when "010011" => return (pwl => 7, phl => 6, half => true);                                    -- PSMT8
      when "010100" => return (pwl => 7, phl => 7, half => true);                                    -- PSMT4
      when others   => return (pwl => 6, phl => 5, half => false);   -- 32-bit page (also PSMT8H, PSMT4HL, PSMT4HH)
    end case;
  end function;

  -- Pages in a row: BW, or BW / 2 for PSMT8 and PSMT4, at least 1 (gs_addr, page_address of the CPU GS)
  function ovl_per_row(bw : std_logic_vector(5 downto 0); half : boolean) return natural is
    variable r : natural range 0 to 63;
  begin
    if half then
      r := to_integer(unsigned(bw(5 downto 1)));
    else
      r := to_integer(unsigned(bw));
    end if;
    if r = 0 then
      r := 1;
    end if;
    return r;
  end function;

  function ovl_clamp(v : integer; lo, hi : natural) return natural is
  begin
    if v < lo then
      return lo;
    elsif v > hi then
      return hi;
    end if;
    return v;
  end function;

  -- Range of the texel coordinate on one axis after the wrap (the wrap rule of gs_tex). known: the coordinate
  -- before the wrap is in lo to hi (lo <= hi). Else the coordinate is not known.
  function ovl_wrap(known : std_logic; lo, hi : integer; mode : std_logic_vector(1 downto 0);
                    lg : natural range 0 to 10; mn, mx : unsigned(9 downto 0)) return ovl_cr_t is
    variable sm : natural range 0 to 1023;
    variable m0 : natural range 0 to 1023;
    variable m1 : natural range 0 to 1023;
    variable r  : ovl_cr_t;
  begin
    sm := to_integer(shift_right(to_unsigned(1023, 10), 10 - lg));   -- 2^lg - 1
    m0 := to_integer(mn);
    m1 := to_integer(mx);
    case mode is
      when "00" =>                                   -- REPEAT: v and (2^lg - 1), no change inside 0 to 2^lg - 1
        if known = '1' and lo >= 0 and hi <= sm then
          r := (lo => lo, hi => hi);
        else
          r := (lo => 0, hi => sm);
        end if;
      when "01" =>                                   -- CLAMP: a monotonic function of v
        if known = '1' then
          r := (lo => ovl_clamp(lo, 0, sm), hi => ovl_clamp(hi, 0, sm));
        else
          r := (lo => 0, hi => sm);
        end if;
      when "10" =>                                   -- REGION_CLAMP: monotonic if MIN <= MAX, else MIN or MAX
        if m0 > m1 then
          r := (lo => m1, hi => m0);
        elsif known = '1' then
          r := (lo => ovl_clamp(lo, m0, m1), hi => ovl_clamp(hi, m0, m1));
        else
          r := (lo => m0, hi => m1);
        end if;
      when others =>                                 -- REGION_REPEAT: (v and MIN) or MAX is in MAX to (MIN or MAX)
        r := (lo => m1, hi => to_integer(mn or mx));
    end case;
    return r;
  end function;

  -- Number of pages hi - lo + 1 + extra, 0 if hi < lo, 512 (all of the 4 MiB) if the value is 512 or more
  function ovl_np(lo, hi : natural; extra : natural range 0 to 1) return natural is
    variable n : integer;
  begin
    n := hi - lo + 1 + extra;
    if n <= 0 then
      return 0;
    elsif n >= 512 then
      return 512;
    end if;
    return n;
  end function;

  -- Two page ranges a to a + na - 1 and b to b + nb - 1 (modulo 512 pages) have a common page
  function ovl_hit(a : unsigned(8 downto 0); na : natural range 0 to 512;
                   b : unsigned(8 downto 0); nb : natural range 0 to 512) return std_logic is
  begin
    if na = 0 or nb = 0 then
      return '0';
    end if;
    if na = 512 or nb = 512 then
      return '1';
    end if;
    if to_integer(b - a) < na or to_integer(a - b) < nb then
      return '1';
    end if;
    return '0';
  end function;

  -- '1' if the primitive can change a bit of the frame: FBMSK does not block all bits that the format uses.
  -- Only the 8 formats of gs_blend, the other formats give '1'.
  function ovl_fb_wr(frame : std_logic_vector(63 downto 0)) return std_logic is
    variable m : std_logic_vector(31 downto 0);
  begin
    m := frame(63 downto 32);
    case frame(29 downto 24) is
      when "000000" | "110000" =>                                  -- PSMCT32, PSMZ32
        if m = x"FFFFFFFF" then return '0'; end if;
      when "000001" | "110001" =>                                  -- PSMCT24, PSMZ24
        if m(23 downto 0) = x"FFFFFF" then return '0'; end if;
      when "000010" | "001010" =>                                  -- PSMCT16, PSMCT16S
        if m(31) = '1' and m(23 downto 19) = "11111" and m(15 downto 11) = "11111" and m(7 downto 3) = "11111" then
          return '0';
        end if;
      when "110010" | "111010" =>                                  -- PSMZ16, PSMZ16S
        if m(15 downto 0) = x"FFFF" then return '0'; end if;
      when others => null;
    end case;
    return '1';
  end function;

  -- Entry of the FIFO of the register writes with the flags of the register number (HWREG, texture unit, CLUT load).
  -- The pop logic of the core uses the flags of the head entry without a decoder.
  function fifo_item(reg : std_logic_vector(7 downto 0); data : std_logic_vector(63 downto 0)) return std_logic_vector is
    variable clutwr : std_logic := '0';
    variable tex    : std_logic := '0';
    variable hw     : std_logic := '0';
  begin
    if reg = x"54" then
      hw := '1';
    end if;
    case reg is
      when x"06" | x"07" | x"16" | x"17" => clutwr := '1';
      when others => null;
    end case;
    case reg is
      when x"06" | x"07" | x"16" | x"17" | x"08" | x"09" | x"1C" | x"3B" |
           x"14" | x"15" => tex := '1';
      when others => null;
    end case;
    return clutwr & tex & hw & '0' & reg & data;
  end function;

  -- nibble mask of a byte enable: both nibbles of an enabled byte
  function be_to_nm(be : std_logic_vector(3 downto 0)) return std_logic_vector is
    variable m : std_logic_vector(7 downto 0);
  begin
    for i in 0 to 3 loop
      m(2 * i)     := be(i);
      m(2 * i + 1) := be(i);
    end loop;
    return m;
  end function;

  -- byte enable of a nibble mask: a byte is written if one of its nibbles is
  function nm_to_be(nm : std_logic_vector(7 downto 0)) return std_logic_vector is
    variable b : std_logic_vector(3 downto 0);
  begin
    for i in 0 to 3 loop
      b(i) := nm(2 * i) or nm(2 * i + 1);
    end loop;
    return b;
  end function;

  -- '1' if the format is one of the 8 formats of gs_blend
  function is_blend_fmt(psm : std_logic_vector(5 downto 0)) return std_logic is
  begin
    case psm is
      when "000000" | "000001" | "000010" | "001010" | "110000" | "110001" | "110010" | "111010" => return '1';
      when others => return '0';
    end case;
  end function;

  -- '1' if the pixel write needs the old frame word: blend with the destination, DATE,
  -- a FBMSK bit that the format uses, or AFAIL RGB_ONLY (the alpha byte stays)
  function need_frame_read(test : std_logic_vector(63 downto 0); frame : std_logic_vector(63 downto 0);
                           alpha : std_logic_vector(63 downto 0); abe : std_logic) return std_logic is
    variable m    : std_logic_vector(31 downto 0);
    variable used : std_logic_vector(31 downto 0);
    variable refs : boolean;
  begin
    m    := frame(63 downto 32);
    used := (others => '0');
    case frame(29 downto 24) is
      when "000001" | "110001"            => used(23 downto 0) := m(23 downto 0);
      when "000010" | "001010"            => used(15 downto 0) := m(31) & m(23 downto 19) & m(15 downto 11) & m(7 downto 3);
      when "110010" | "111010"            => used(15 downto 0) := m(15 downto 0);
      when others                         => used := m;
    end case;
    refs := alpha(1 downto 0) = "01" or alpha(3 downto 2) = "01" or alpha(5 downto 4) = "01" or alpha(7 downto 6) = "01";
    if test(14) = '1' and DATE_OK then
      return '1';
    end if;
    if (abe = '1' and refs) or unsigned(used) /= 0 or (test(0) = '1' and test(13 downto 12) = "11") then
      return '1';
    end if;
    return '0';
  end function;

begin

  unpack : entity work.gif_unpack
    port map (
      clk         => clk,
      i_reset     => i_gif_reset,
      i_valid     => in_accept,
      i_path      => i_path,
      i_data      => i_data,
      o_w0_valid  => u_w0_valid,
      o_w0_reg    => u_w0_reg,
      o_w0_data   => u_w0_data,
      o_w1_valid  => u_w1_valid,
      o_w1_reg    => u_w1_reg,
      o_w1_data   => u_w1_data,
      o_img_valid => u_img_valid,
      o_img_data  => u_img_data
    );

  -- input: a quadword is accepted if the FIFO has room for the writes of 2 quadwords
  o_ready   <= '1' when count <= READY_MAX else '0';
  in_accept <= i_valid when count <= READY_MAX else '0';
  o_img_valid <= u_img_valid;

  -- FIFO: push 0 to 2 register writes or 1 IMAGE quadword, pop 1 entry
  -- No pop while a primitive runs or while a pixel is in the pipeline (hazard rule 7).
  -- An IMAGE quadword and a write of HWREG (0x54) go to gs_xfer. They need the same quiet state.
  -- All other entries also wait until gs_xfer has written its last pixel (xf_quiet).
  fifo_head <= fifo_b1(rd_ptr / 2) when rd_ptr mod 2 = 1 else fifo_b0(rd_ptr / 2);
  hd_img   <= fifo_head(72);
  pop_reg  <= fifo_head(71 downto 64);
  pop_data <= fifo_head(63 downto 0);
  hd_hw    <= fifo_head(73);
  hd_feed  <= hd_img or hd_hw;
  hd_tex   <= fifo_head(74);
  hd_clutwr <= fifo_head(75);
  quiet    <= '1' when pend = '0' and src_busy = '0' and inflight = 0 and res_count = 0 and q_hold_s = '0' else '0';
  tex_gate <= '1' when hd_tex = '0' else (b_ready and a_ready);
  pop_reg_ok  <= '1' when count > 0 and hd_feed = '0' and quiet = '1' and xf_quiet = '1' and cf = CF_IDLE and tex_gate = '1' else '0';
  pop_feed_ok <= '1' when count > 0 and hd_feed = '1' and quiet = '1' and cf = CF_IDLE and x_ready = '1' and xf_count <= XF_ROOM else '0';
  -- Tile chain (CHAIN, PLAN_PERFORMANCE S9a): in the state TT_CW the core takes only vertex writes (RGBAQ, ST, UV,
  -- XYZF2, XYZ2, FOG, XYZF3, XYZ3). They do not change the context, thus the next primitive is a tile triangle with
  -- the context of the chain (see "Tile chain" at the process latch).
  hd_vert  <= '1' when pop_reg = x"01" or pop_reg = x"02" or pop_reg = x"03" or pop_reg = x"04" or pop_reg = x"05" or
                       pop_reg = x"0A" or pop_reg = x"0C" or pop_reg = x"0D" else '0';
  -- Setup pipe (TT_PIPE, PLAN_PERFORMANCE S9b): the core also takes vertex writes in the state TT_RUN while
  -- gs_tri_dda rasters a triangle of the chain and no triangle waits in its setup pipe (tt_qs = '0').
  -- G-S1 (CH_PRIM, KNOWLEDGE K232): a PRIM write with the value of PRIM (prim_sh) also continues the chain. It changes
  -- no value of the context. gs_vertex gets it as before (the vertex count starts again). GoW2 writes PRIM again
  -- before most strips (the PRE bit of the GIF tag). In fight frame 10500, 3276 of about 3640 chain breaks are such
  -- writes.
  -- CH_FAST 4 (KNOWLEDGE K239): the core also takes vertex writes while a triangle waits in the setup pipe
  -- (tt_qs = '1'). gs_tri_dda has the values of that triangle. The triangle that the core then decides waits in the
  -- record with tt_cp = '1' (rule 4 of the setup pipe), and tt_cp stops the pops.
  hd_peq   <= '1' when CH_PRIM and pop_reg = x"00" and pop_data(10 downto 0) = prim_sh else '0';
  hd_chw   <= hd_vert or hd_peq;
  ch_ok    <= '1' when CHAIN and tt_st = TT_CW and src_nt = '0' else
              '1' when TT_PIPE and tt_st = TT_RUN and tt_fin = '0' and p_spr = '0' and ti_done = '0' and
                       (tt_qs = '0' or CHF_POP) and src_np = '0' else '0';
  pop_ch   <= '1' when ch_ok = '1' and tt_cnt = 0 and tt_cp = '0' and count > 0 and hd_feed = '0' and
                       hd_tex = '0' and hd_chw = '1' and pend = '0' and inflight = 0 and
                       res_count = 0 and q_hold_s = '0' and xf_quiet = '1' and cf = CF_IDLE else '0';
  pop      <= pop_reg_ok or pop_feed_ok or pop_ch;
  pop_r    <= pop and not hd_img;

  -- The items of this clock: gif_unpack gives one quadword in each clock, thus 0 to 2 register writes (w0, w1 only
  -- with w0) or one IMAGE quadword (never with a register write). The first item goes to the entry wr_ptr, the
  -- second item to the entry wr_ptr + 1: the two items go to different banks.
  push0_v  <= u_w0_valid or u_w1_valid or u_img_valid;
  push0_d  <= fifo_item(u_w0_reg, u_w0_data) when u_w0_valid = '1' else
              fifo_item(u_w1_reg, u_w1_data) when u_w1_valid = '1' else
              ("000" & '1' & x"00" & x"0000000000000000");
  push1_v  <= u_w0_valid and u_w1_valid;
  push1_d  <= fifo_item(u_w1_reg, u_w1_data);
  wr_odd   <= '1' when wr_ptr mod 2 = 1 else '0';
  wr_half  <= wr_ptr / 2;
  fb0_we   <= push0_v when wr_odd = '0' else push1_v;
  fb0_d    <= push0_d when wr_odd = '0' else push1_d;
  fb0_a    <= wr_half when wr_odd = '0' else (wr_half + 1) mod (DEPTH / 2);
  fb1_we   <= push0_v when wr_odd = '1' else push1_v;
  fb1_d    <= push0_d when wr_odd = '1' else push1_d;

  fifo_bank0 : process (clk)
  begin
    if rising_edge(clk) then
      if fb0_we = '1' then
        fifo_b0(fb0_a) <= fb0_d;
      end if;
    end if;
  end process;

  fifo_bank1 : process (clk)
  begin
    if rising_edge(clk) then
      if fb1_we = '1' then
        fifo_b1(wr_half) <= fb1_d;
      end if;
    end if;
  end process;

  -- The IMAGE quadword is alone in its clock, thus its entry is wr_ptr.
  img_ram : process (clk)
  begin
    if rising_edge(clk) then
      if u_img_valid = '1' then
        img_fifo(wr_ptr) <= u_img_data;
      end if;
    end if;
  end process;

  fifo_proc : process (clk)
    variable wp : natural range 0 to DEPTH - 1;
    variable n  : natural range 0 to 3;
  begin
    if rising_edge(clk) then
      in_valid_d <= in_accept;
      wp := wr_ptr;
      n  := 0;
      if u_w0_valid = '1' then
        wp := (wp + 1) mod DEPTH;
        n  := n + 1;
      end if;
      if u_w1_valid = '1' then
        wp := (wp + 1) mod DEPTH;
        n  := n + 1;
      end if;
      if u_img_valid = '1' then
        wp := (wp + 1) mod DEPTH;
        n  := n + 1;
      end if;
      wr_ptr <= wp;
      if pop = '1' then
        rd_ptr <= (rd_ptr + 1) mod DEPTH;
        count  <= count + n - 1;
      else
        count  <= count + n;
      end if;
      -- A vertex write makes a primitive record in the next clock
      if pop_r = '1' and (pop_reg = x"04" or pop_reg = x"05" or pop_reg = x"0C" or pop_reg = x"0D") then
        pend <= '1';
      else
        pend <= '0';
      end if;
      if i_reset = '1' then
        wr_ptr     <= 0;
        rd_ptr     <= 0;
        count      <= 0;
        pend       <= '0';
        in_valid_d <= '0';
      end if;
    end if;
  end process;

  vertex : entity work.gs_vertex
    port map (
      clk     => clk,
      i_reset => i_reset,
      i_valid => pop_r,
      i_reg   => pop_reg,
      i_data  => pop_data,
      o_valid => v_valid,
      o_prim  => v_prim
    );

  -- register file
  regs : process (clk)
  begin
    if rising_edge(clk) then
      -- copy of PRIM for the chain rule of CH_PRIM (the value of gs_vertex)
      if pop_r = '1' and pop_reg = x"00" then prim_sh <= pop_data(10 downto 0); end if;
      if i_reset = '1' then prim_sh <= (others => '0'); end if;
      if pop_r = '1' then
        case pop_reg is
          when x"4C" => frame_r(0)   <= pop_data;
          when x"4D" => frame_r(1)   <= pop_data;
          when x"4E" => zbuf_r(0)    <= pop_data;
          when x"4F" => zbuf_r(1)    <= pop_data;
          when x"40" => scissor_r(0) <= pop_data;
          when x"41" => scissor_r(1) <= pop_data;
          when x"47" => test_r(0)    <= pop_data;
          when x"48" => test_r(1)    <= pop_data;
          when x"42" => alpha_r(0)   <= pop_data;
          when x"43" => alpha_r(1)   <= pop_data;
          when x"4A" => fba_r(0)     <= pop_data(0);
          when x"4B" => fba_r(1)     <= pop_data(0);
          when x"46" => colclamp_r   <= pop_data(0);
          when x"49" => pabe_r       <= pop_data(0);
          when x"22" => scanmsk_r    <= pop_data(1 downto 0);
          when x"50" => bltbuf_r     <= pop_data;
          when x"51" => trxpos_r     <= pop_data;
          when x"52" => trxreg_r     <= pop_data;
          when x"06" => tex0_a(0)    <= pop_data;
          when x"07" => tex0_a(1)    <= pop_data;
          when x"16" => tex0_a(0)    <= (tex0_a(0) and not x"FFFFFFE003F00000") or (pop_data and x"FFFFFFE003F00000");
          when x"17" => tex0_a(1)    <= (tex0_a(1) and not x"FFFFFFE003F00000") or (pop_data and x"FFFFFFE003F00000");
          when x"08" => clamp_a(0)   <= pop_data;
          when x"09" => clamp_a(1)   <= pop_data;
          when x"14" => tex1_mmag(0) <= pop_data(5);
          when x"15" => tex1_mmag(1) <= pop_data(5);
          when x"3B" => texa_r       <= pop_data;
          when others => null;
        end case;
      end if;
      if i_reset = '1' then
        frame_r    <= (others => (others => '0'));
        zbuf_r     <= (others => (others => '0'));
        scissor_r  <= (others => (others => '0'));
        test_r     <= (others => (others => '0'));
        alpha_r    <= (others => (others => '0'));
        fba_r      <= "00";
        scanmsk_r  <= "00";
        colclamp_r <= '0';
        pabe_r     <= '0';
        bltbuf_r   <= (others => '0');
        trxpos_r   <= (others => '0');
        trxreg_r   <= (others => '0');
        tex1_mmag  <= "00";
        texa_r     <= (others => '0');
        tex0_a     <= (others => (others => '0'));
        clamp_a    <= (others => (others => '0'));
      end if;
    end if;
  end process;

  -- primitive start
  ctx         <= 1 when v_prim.ctxt = '1' else 0;
  frame_sel   <= frame_r(ctx);
  zbuf_sel    <= zbuf_r(ctx);
  scissor_sel <= scissor_r(ctx);
  test_sel    <= test_r(ctx);
  zte_sel     <= test_sel(16);
  is_sprite   <= '1' when v_valid = '1' and v_prim.ptype = "110" else '0';
  is_tri      <= '1' when v_valid = '1' and (v_prim.ptype = "011" or v_prim.ptype = "100" or v_prim.ptype = "101") else '0';
  is_line     <= '1' when v_valid = '1' and (v_prim.ptype = "000" or v_prim.ptype = "001" or v_prim.ptype = "010") else '0';
  xyz0        <= v_prim.v(0).z & v_prim.v(0).y & v_prim.v(0).x;
  xyz1        <= v_prim.v(1).z & v_prim.v(1).y & v_prim.v(1).x;
  xyz2        <= v_prim.v(2).z & v_prim.v(2).y & v_prim.v(2).x;
  -- A point has one vertex (vertex 0). gs_line takes the last vertex at i_xyz1 and i_rgbaq.
  l_xyz1      <= xyz0 when v_prim.ptype = "000" else xyz1;
  l_rgbaq     <= x"00000000" & v_prim.v(0).rgba when v_prim.ptype = "000" else x"00000000" & v_prim.v(1).rgba;
  -- Flat colour of the primitive: sprite vertex 1, triangle vertex 2, point vertex 0, line vertex 1
  flat_rgba   <= v_prim.v(1).rgba when (v_prim.ptype = "110" or v_prim.ptype = "001" or v_prim.ptype = "010") else
                 v_prim.v(0).rgba when v_prim.ptype = "000" else
                 v_prim.v(2).rgba;
  flat_z      <= v_prim.v(1).z when v_prim.ptype = "110" else v_prim.v(0).z;
  -- The colour is flat if IIP = 0 or the colours of the used vertices are equal
  col_flat    <= '1' when v_prim.ptype = "110" or v_prim.ptype = "000" else
                 '1' when v_prim.attr(3) = '0' else
                 '1' when (v_prim.ptype = "001" or v_prim.ptype = "010") and v_prim.v(0).rgba = v_prim.v(1).rgba else
                 '1' when (v_prim.ptype = "011" or v_prim.ptype = "100" or v_prim.ptype = "101") and
                          v_prim.v(0).rgba = v_prim.v(1).rgba and v_prim.v(1).rgba = v_prim.v(2).rgba else
                 '0';
  z_flat      <= '1' when v_prim.ptype = "110" or v_prim.ptype = "000" else
                 '1' when (v_prim.ptype = "001" or v_prim.ptype = "010") and v_prim.v(0).z = v_prim.v(1).z else
                 '1' when (v_prim.ptype = "011" or v_prim.ptype = "100" or v_prim.ptype = "101") and
                          v_prim.v(0).z = v_prim.v(1).z and v_prim.v(1).z = v_prim.v(2).z else
                 '0';
  -- A textured primitive: sprite or triangle with TME (nearest filter or bilinear filter, TEX1 MMAG).
  -- Other TME cases (point, line) are drawn without a texture and set flag 1.
  tme_c       <= v_prim.attr(4);
  tex_ok_c    <= tme_c and (is_sprite or is_tri);
  lin_c       <= tex1_mmag(ctx);
  -- Sprite through gs_tri_dda (SPR_FIXED): a SPRITE with texture starts gs_tri_dda as a textured triangle (kind
  -- K_TTR). spm selects the vertex values (it does not use v_valid: the start can come some clocks after start_any).
  --   vertex 0: (X0, Y0), (U0, V0) or (S0, T0).  vertex 1: (X1, Y0), (U1, V0) or (S1, T0).  vertex 2: vertex 1 of the sprite.
  --   Z, Q and the colour of the three vertices come from vertex 1 of the sprite (IIP = 0).
  spf_c       <= '1' when SPR_FIXED and is_sprite = '1' and tex_ok_c = '1' else '0';
  spm         <= '1' when SPR_FIXED and v_prim.ptype = "110" else '0';
  dv_xyz0     <= v_prim.v(1).z & v_prim.v(0).y & v_prim.v(0).x when spm = '1' else xyz0;
  dv_xyz1     <= v_prim.v(1).z & v_prim.v(0).y & v_prim.v(1).x when spm = '1' else xyz1;
  dv_xyz2     <= xyz1 when spm = '1' else xyz2;
  dv_c0       <= v_prim.v(1).rgba when spm = '1' else v_prim.v(0).rgba;
  dv_c1       <= v_prim.v(1).rgba;
  dv_c2       <= v_prim.v(1).rgba when spm = '1' else v_prim.v(2).rgba;
  dv_st0      <= v_prim.v(0).t & v_prim.v(0).s;
  dv_st1      <= v_prim.v(0).t & v_prim.v(1).s when spm = '1' else v_prim.v(1).t & v_prim.v(1).s;
  dv_st2      <= v_prim.v(1).t & v_prim.v(1).s when spm = '1' else v_prim.v(2).t & v_prim.v(2).s;
  dv_q0       <= v_prim.v(1).q when spm = '1' else v_prim.v(0).q;
  dv_q1       <= v_prim.v(1).q;
  dv_q2       <= v_prim.v(1).q when spm = '1' else v_prim.v(2).q;
  dv_uv0      <= "00" & v_prim.v(0).v & "00" & v_prim.v(0).u;
  dv_uv1      <= "00" & v_prim.v(0).v & "00" & v_prim.v(1).u when spm = '1' else "00" & v_prim.v(1).v & "00" & v_prim.v(1).u;
  dv_uv2      <= "00" & v_prim.v(1).v & "00" & v_prim.v(1).u when spm = '1' else "00" & v_prim.v(2).v & "00" & v_prim.v(2).u;
  dv_iip      <= v_prim.attr(3) and not spm;
  -- Diagonal order (see the header of gs_tri_cov). The start for the pixel path uses it if the overlap rule is true
  -- and dg_r = '1'. dg_r = '1': each pixel (x, y) of the sprite reads only the texels (x - 1, y - 1), (x, y - 1),
  -- (x - 1, y) and (x, y), and a texel (i, j) is the frame word of the pixel (i, j):
  --   FST = 1, bilinear filter, X1 - X0 = U1 - U0 > 0, Y1 - Y0 = V1 - V0 > 0 (one texel for each pixel, the planes
  --   of gs_tri_dda are exact for this ratio), -8 <= U0 - X0 < 8 and -8 <= V0 - Y0 < 8 (X, Y minus XYOFFSET),
  --   WMS = WMT = CLAMP, X1 <= 16 * 2^TW, Y1 <= 16 * 2^TH, TBP0 = 32 * FBP, TBW = FBW, the texture format and the
  --   frame format are PSMCT32 or PSMCT24, and the primitive does not write Z.
  -- Then the pixels (x - 1, y - 1), (x, y - 1) and (x - 1, y) are the only pixels that must be before (x, y).
  -- The diagonal order keeps this. The word scoreboard keeps the order of the texel reads and the writes.
  p_dg : process (clk)
    variable x0r, x1r, y0r, y1r : signed(17 downto 0);
    variable x2r, y2r : signed(17 downto 0);
    variable dxs, dys, dus, dvs, ou, ov : signed(17 downto 0);
    variable tw, th : natural range 0 to 15;
    variable ok, ow, cpk : boolean;
    variable sx, sy : signed(17 downto 0);
  begin
    if rising_edge(clk) then
      x0r := signed(resize(unsigned(v_prim.v(0).x), 18)) - signed(resize(unsigned(v_prim.ofx), 18));
      x1r := signed(resize(unsigned(v_prim.v(1).x), 18)) - signed(resize(unsigned(v_prim.ofx), 18));
      y0r := signed(resize(unsigned(v_prim.v(0).y), 18)) - signed(resize(unsigned(v_prim.ofy), 18));
      y1r := signed(resize(unsigned(v_prim.v(1).y), 18)) - signed(resize(unsigned(v_prim.ofy), 18));
      dxs := x1r - x0r;
      dys := y1r - y0r;
      dus := signed(resize(unsigned(v_prim.v(1).u), 18)) - signed(resize(unsigned(v_prim.v(0).u), 18));
      dvs := signed(resize(unsigned(v_prim.v(1).v), 18)) - signed(resize(unsigned(v_prim.v(0).v), 18));
      ou  := signed(resize(unsigned(v_prim.v(0).u), 18)) - x0r + 8;
      ov  := signed(resize(unsigned(v_prim.v(0).v), 18)) - y0r + 8;
      tw  := to_integer(unsigned(tex0_a(ctx)(29 downto 26)));
      th  := to_integer(unsigned(tex0_a(ctx)(33 downto 30)));
      ok  := SPR_FIXED and v_prim.ptype = "110" and v_prim.attr(8) = '1' and v_prim.attr(4) = '1' and lin_c = '1';
      ok  := ok and dxs > 0 and dys > 0 and dxs = dus and dys = dvs;
      ok  := ok and ou >= 0 and ou < 16 and ov >= 0 and ov < 16;
      ok  := ok and clamp_a(ctx)(3 downto 0) = "0101";
      ok  := ok and tw <= 10 and th <= 10 and x1r <= shift_left(to_signed(16, 18), tw) and y1r <= shift_left(to_signed(16, 18), th);
      ok  := ok and tex0_a(ctx)(13 downto 0) = frame_sel(8 downto 0) & "00000" and tex0_a(ctx)(19 downto 14) = frame_sel(21 downto 16);
      ok  := ok and tex0_a(ctx)(25 downto 21) = "00000" and frame_sel(29 downto 25) = "00000";
      ok  := ok and (zte_sel = '0' or zbuf_sel(32) = '1');
      if ok then dg_r <= '1'; else dg_r <= '0'; end if;
      -- Own word rule (with SPR_FIXED): the texel of each pixel (x, y) of a TRIANGLE or a SPRITE is the frame word of the
      --   pixel (x, y). FST = 1, nearest filter, U - X and V - Y are the same at the vertices (three of a TRIANGLE, two of
      --   a SPRITE) and are in 0 to 15 (the planes of gs_tri_dda are exact then: U = 16 x + U0 - X0), WMS and WMT are
      --   REPEAT or CLAMP, each X is in 0 to 16 * 2^TW and each Y is in 0 to 16 * 2^TH, TBP0 = 32 * FBP, TBW = FBW, and
      --   the primitive does not write Z. Formats: the texture is PSMCT32, PSMCT24, PSMT8H, PSMT4HL or PSMT4HH and the
      --   frame is PSMCT32 or PSMCT24, or the texture and the frame are both PSMCT16 or both PSMCT16S (a pixel reads
      --   only its own 16 bits of the word). Then no pixel reads a value that another pixel of the primitive writes.
      --   The overlap rule is false.
      -- stage 1 (at start_any, as the overlap rule): the differences and the simple conditions
      if start_any = '1' then
        x2r := signed(resize(unsigned(v_prim.v(2).x), 18)) - signed(resize(unsigned(v_prim.ofx), 18));
        y2r := signed(resize(unsigned(v_prim.v(2).y), 18)) - signed(resize(unsigned(v_prim.ofy), 18));
        if v_prim.ptype = "110" then x2r := x1r; y2r := y1r; end if;    -- a SPRITE has two vertices
        w1_x(0) <= x0r; w1_x(1) <= x1r; w1_x(2) <= x2r;
        w1_y(0) <= y0r; w1_y(1) <= y1r; w1_y(2) <= y2r;
        w1_cu(0) <= signed(resize(unsigned(v_prim.v(0).u), 18)) - x0r;
        w1_cu(1) <= signed(resize(unsigned(v_prim.v(1).u), 18)) - x1r;
        if v_prim.ptype = "110" then w1_cu(2) <= signed(resize(unsigned(v_prim.v(1).u), 18)) - x2r;
        else w1_cu(2) <= signed(resize(unsigned(v_prim.v(2).u), 18)) - x2r; end if;
        w1_cv(0) <= signed(resize(unsigned(v_prim.v(0).v), 18)) - y0r;
        w1_cv(1) <= signed(resize(unsigned(v_prim.v(1).v), 18)) - y1r;
        if v_prim.ptype = "110" then w1_cv(2) <= signed(resize(unsigned(v_prim.v(1).v), 18)) - y2r;
        else w1_cv(2) <= signed(resize(unsigned(v_prim.v(2).v), 18)) - y2r; end if;
        w1_xlim <= shift_left(to_signed(16, 18), tw);
        w1_ylim <= shift_left(to_signed(16, 18), th);
        ok  := SPR_FIXED and (v_prim.ptype = "011" or v_prim.ptype = "100" or v_prim.ptype = "101" or v_prim.ptype = "110") and
               v_prim.attr(8) = '1' and v_prim.attr(4) = '1' and lin_c = '0';
        ok  := ok and clamp_a(ctx)(1) = '0' and clamp_a(ctx)(3) = '0';
        ok  := ok and tw <= 10 and th <= 10;
        ok  := ok and tex0_a(ctx)(13 downto 0) = frame_sel(8 downto 0) & "00000" and tex0_a(ctx)(19 downto 14) = frame_sel(21 downto 16);
        ok  := ok and (((tex0_a(ctx)(25 downto 21) = "00000" or tex0_a(ctx)(25 downto 20) = "011011" or
                         tex0_a(ctx)(25 downto 20) = "100100" or tex0_a(ctx)(25 downto 20) = "101100") and
                        frame_sel(29 downto 25) = "00000") or
                       ((tex0_a(ctx)(25 downto 20) = "000010" or tex0_a(ctx)(25 downto 20) = "001010") and
                        frame_sel(29 downto 24) = tex0_a(ctx)(25 downto 20)));
        ok  := ok and (zte_sel = '0' or zbuf_sel(32) = '1');
        if ok then w1_ok <= '1'; else w1_ok <= '0'; end if;
        -- shifted rectangle rule: a SPRITE, FST = 1, nearest filter, WMS and WMT are REPEAT or CLAMP, TBP0 = 32 * FBP,
        -- TBW = FBW, the texture and the frame have the same format (PSMCT32, PSMCT24, PSMCT16 or PSMCT16S), no Z write
        ok  := SPR_FIXED and OVL_RECT and v_prim.ptype = "110" and v_prim.attr(8) = '1' and v_prim.attr(4) = '1' and
               lin_c = '0' and clamp_a(ctx)(1) = '0' and clamp_a(ctx)(3) = '0' and tw <= 10 and th <= 10;
        ok  := ok and tex0_a(ctx)(13 downto 0) = frame_sel(8 downto 0) & "00000" and tex0_a(ctx)(19 downto 14) = frame_sel(21 downto 16);
        ok  := ok and tex0_a(ctx)(25 downto 20) = frame_sel(29 downto 24) and
               (frame_sel(29 downto 24) = "000000" or frame_sel(29 downto 24) = "000001" or
                frame_sel(29 downto 24) = "000010" or frame_sel(29 downto 24) = "001010");
        ok  := ok and (zte_sel = '0' or zbuf_sel(32) = '1');
        if ok then w1_sok <= '1'; else w1_sok <= '0'; end if;
        -- copy mode (TCOPY): a SPRITE, FST = 1, WMS and WMT are REPEAT or CLAMP, the texture has no CLUT (PSMCT32,
        -- PSMCT24, PSMCT16, PSMCT16S or the Z format with the same bits), the frame is PSMCT32, PSMCT24, PSMCT16 or
        -- PSMCT16S, no Z read and no Z write. The texture function gives the texel: TFX = DECAL, or TFX = MODULATE
        -- with the colour 0x80 (and the alpha 0x80 if TCC = 1). The filter is a condition of stage 2 (w1_clin).
        ok  := TCOPY and v_prim.ptype = "110" and v_prim.attr(8) = '1' and v_prim.attr(4) = '1' and
               clamp_a(ctx)(1) = '0' and clamp_a(ctx)(3) = '0' and tw <= 10 and th <= 10;
        ok  := ok and (tex0_a(ctx)(36 downto 35) = "01" or
                       (tex0_a(ctx)(36 downto 35) = "00" and flat_rgba(23 downto 0) = x"808080" and
                        (tex0_a(ctx)(34) = '0' or flat_rgba(31 downto 24) = x"80")));
        ok  := ok and (tex0_a(ctx)(25 downto 20) = "000000" or tex0_a(ctx)(25 downto 20) = "000001" or
                       tex0_a(ctx)(25 downto 20) = "000010" or tex0_a(ctx)(25 downto 20) = "001010" or
                       tex0_a(ctx)(25 downto 20) = "110000" or tex0_a(ctx)(25 downto 20) = "110001" or
                       tex0_a(ctx)(25 downto 20) = "110010" or tex0_a(ctx)(25 downto 20) = "111010");
        ok  := ok and (frame_sel(29 downto 24) = "000000" or frame_sel(29 downto 24) = "000001" or
                       frame_sel(29 downto 24) = "000010" or frame_sel(29 downto 24) = "001010");
        ok  := ok and (zte_sel = '0' or (zbuf_sel(32) = '1' and nz_c = '0'));
        if ok then w1_cok <= '1'; else w1_cok <= '0'; end if;
        w1_clin <= lin_c;
        -- the pixels of the SPRITE: ceil(min / 16) to ceil(max / 16) - 1 on each axis
        if x0r < x1r then
          w1_xl <= shift_right(x0r + 15, 4); w1_xh <= shift_right(x1r + 15, 4) - 1;
        else
          w1_xl <= shift_right(x1r + 15, 4); w1_xh <= shift_right(x0r + 15, 4) - 1;
        end if;
        if y0r < y1r then
          w1_yl <= shift_right(y0r + 15, 4); w1_yh <= shift_right(y1r + 15, 4) - 1;
        else
          w1_yl <= shift_right(y1r + 15, 4); w1_yh <= shift_right(y0r + 15, 4) - 1;
        end if;
      end if;
      -- stage 2: the compares. Stages 3 to 5 keep the result for the result clock of the overlap rule.
      ok := w1_ok = '1' and w1_cu(0) >= 0 and w1_cu(0) < 16 and w1_cv(0) >= 0 and w1_cv(0) < 16;
      ok := ok and w1_cu(1) = w1_cu(0) and w1_cu(2) = w1_cu(0) and w1_cv(1) = w1_cv(0) and w1_cv(2) = w1_cv(0);
      for k in 0 to 2 loop
        ok := ok and w1_x(k) >= 0 and w1_x(k) <= w1_xlim and w1_y(k) >= 0 and w1_y(k) <= w1_ylim;
      end loop;
      -- Shifted rectangle rule (OVL_RECT, KNOWLEDGE K161): U - X and V - Y are the same at the two vertices of the
      --   SPRITE. Then the texel of the pixel (x, y) is (x + sx, y + sy) with sx = floor((U - X) / 16) and
      --   sy = floor((V - Y) / 16). If the shifted rectangle and the pixel rectangle do not intersect, and the texels
      --   are in 0 to 2^TW - 1 and 0 to 2^TH - 1 (no wrap), no pixel reads a value that the primitive writes. With
      --   PSMCT16, PSMCT16S and PSMCT24 two pixels can share a word, but each pixel writes only its own bits.
      --   Example: the channel shuffle of GoW2 (8 pixel columns, U = X - 7.5, texture = frame, PSMCT16).
      sx := shift_right(w1_cu(0), 4);
      sy := shift_right(w1_cv(0), 4);
      ow := w1_sok = '1' and w1_cu(1) = w1_cu(0) and w1_cv(1) = w1_cv(0);
      ow := ow and (sx > w1_xh - w1_xl or w1_xh - w1_xl < -sx or sy > w1_yh - w1_yl or w1_yh - w1_yl < -sy);
      ow := ow and w1_xl + sx >= 0 and w1_yl + sy >= 0 and
            shift_left(w1_xh + sx, 4) < w1_xlim and shift_left(w1_yh + sy, 4) < w1_ylim;
      if ok or ow then w_own(2) <= '1'; else w_own(2) <= '0'; end if;
      w_own(3 to 5) <= w_own(2 to 4);
      -- Copy mode: U - X and V - Y are the same at the two vertices, thus the texel of the pixel (x, y) is
      --   (x + sx, y + sy). sx is a multiple of 4 and sy is a multiple of 2 (the texels of a tile are one tile of the
      --   texture). The texels are in 0 to 2^TW - 1 and 0 to 2^TH - 1 (no wrap). With the bilinear filter, the
      --   fractions of U - X and V - Y must be 8 / 16: each pixel is then exactly at the centre of one texel and the
      --   weights of the other three texels are 0.
      cpk := w1_cok = '1' and w1_cu(1) = w1_cu(0) and w1_cv(1) = w1_cv(0) and sx(1 downto 0) = "00" and sy(0) = '0';
      cpk := cpk and (w1_clin = '0' or (w1_cu(0)(3 downto 0) = "1000" and w1_cv(0)(3 downto 0) = "1000"));
      cpk := cpk and w1_xl + sx >= 0 and w1_yl + sy >= 0 and
             shift_left(w1_xh + sx, 4) < w1_xlim and shift_left(w1_yh + sy, 4) < w1_ylim;
      if cpk then w_cpy(2) <= '1'; else w_cpy(2) <= '0'; end if;
      w_cpy(3 to 5) <= w_cpy(2 to 4);
      cy_sx <= std_logic_vector(sx(10 downto 0));
      cy_sy <= std_logic_vector(sy(10 downto 0));
    end if;
  end process p_dg;
  own_r       <= w_own(5);
  ovl_fin     <= ovl_res and not own_r;
  d_diag      <= tt_fire_p and dg_r and p_ovl;
  -- With TRI_FIXED each TRIANGLE uses gs_tri_dda, also a flat TRIANGLE without texture (PLAN_PERFORMANCE A2a, A2b,
  -- KNOWLEDGE K229). The tile path (TT_NOTEX) sends these triangles through gs_tri_dda already. Then gs_tri is not made.
  use_iip     <= (is_tri and (tex_ok_c or (not col_flat) or (zte_sel and not z_flat))) or spf_c or
                 (is_tri and C_TRI_FIXED);
  a_pass      <= alpha_pass(test_sel, unsigned(flat_rgba(31 downto 24))) when test_sel(0) = '1' else '1';
  -- Remove a primitive with a flat colour that writes nothing
  skip        <= '1' when col_flat = '1' and tex_ok_c = '0' and test_sel(0) = '1' and a_pass = '0' and
                          (test_sel(13 downto 12) = "00" or
                           (test_sel(13 downto 12) = "10" and (zte_sel = '0' or zbuf_sel(32) = '1'))) else '0';
  start_any   <= (is_sprite or is_tri or is_line) and not skip;
  s_start     <= is_sprite and not skip and not tex_ok_c;
  ts_start    <= is_sprite and tex_ok_c and not spf_c;
  -- quad port: a TRIANGLE without texture with a FRAME format of gs_blend and a ZBUF format of gs_ztest
  q_use       <= '1' when QUAD and is_tri = '1' and tex_ok_c = '0' and is_blend_fmt(frame_sel(29 downto 24)) = '1' and
                          zfmt_ok = '1' else '0';
  -- textured quad triangle: bilinear filter, no CLUT format. The decision waits for the overlap rule (p_ovl, see
  -- "Quad port" in the header): qt_new starts gs_tri_quad and gs_tri_qtex, qt_old starts gs_tri_iip and gs_tri_stq.
  qt_c        <= '1' when QUAD and QTEX and is_tri = '1' and tex_ok_c = '1' and lin_c = '1' and
                          (tex0_a(ctx)(25 downto 20) = "000000" or tex0_a(ctx)(25 downto 20) = "000001" or
                           tex0_a(ctx)(25 downto 20) = "000010" or tex0_a(ctx)(25 downto 20) = "001010") and
                          is_blend_fmt(frame_sel(29 downto 24)) = '1' and zfmt_ok = '1' else '0';
  qt_new      <= '1' when qt_cnt = 1 and p_ovl = '0' else '0';
  qt_old      <= '1' when qt_cnt = 1 and p_ovl = '1' else '0';
  qt_pend     <= '1' when qt_cnt /= 0 else '0';
  tq_start    <= (q_use and not skip) or qt_new;
  t_start     <= is_tri and not use_iip and not skip and not q_use and not tt_c;
  -- TT_NOTEX: a TRIANGLE without texture also uses the tile path. gs_tri_dda gives its planes (kind K_IIP), and the
  -- lanes of gs_ttile are not used.
  -- Tile triangle (TTILE): a TRIANGLE with texture and the bilinear filter, no fog, a frame format and a Z format
  -- with 32-bit words and SCANMSK 0 or 1. The decision waits for the overlap rule (p_ovl is valid when tt_cnt = 1).
  -- p_ovl = '0': gs_tile gets the scissor area and gives o_accept or o_reject (tt_st = TT_CHK). After o_accept
  -- gs_tri_dda starts in the tile mode (tt_fire_t). In the other cases it starts for the pixel path (tt_fire_p).
  tt_c        <= '1' when TTILE and (((is_tri = '1' or spf_c = '1') and tex_ok_c = '1' and (lin_c = '1' or TT_NEAR)) or
                                     (TT_NOTEX and is_tri = '1' and tex_ok_c = '0')) and skip = '0' and
                          v_prim.attr(5) = '0' and scanmsk_r(1) = '0' and
                          (frame_sel(29 downto 24) = "000000" or frame_sel(29 downto 24) = "000001" or
                           frame_sel(29 downto 24) = "110000" or frame_sel(29 downto 24) = "110001" or
                           (TT_CT16 and (frame_sel(29 downto 24) = "000010" or frame_sel(29 downto 24) = "001010"))) and
                          (zte_sel = '0' or zbuf_sel(27 downto 24) = x"0" or zbuf_sel(27 downto 24) = x"1") else '0';
  -- A TRIANGLE with an empty box (tt_empty, see p_tte) does not start: no check, no setup and no drain.
  tt_dec      <= '1' when tt_cnt = 1 else '0';
  tt_tstart   <= tt_dec and not tt_empty and not (p_ovl and ttr_sel) and not tle_busy and not cy_go when tt_st = TT_IDLE or
                 tt_st = TT_CHK else '0';   -- p_ovl: rule of a textured primitive
  tt_fire_t   <= '1' when (tt_st = TT_CHK and tle_acc = '1') or tt_fire_c = '1' else '0';
  tt_fire_p   <= '1' when (tt_dec = '1' and tt_empty = '0' and tt_tstart = '0' and cy_go = '0' and
                           (tt_st = TT_IDLE or tt_st = TT_CHK)) or
                          ((tt_st = TT_CHK or tt_st = TT_CPC) and tle_rej = '1') else '0';
  -- Copy mode (TCOPY, KNOWLEDGE K256): a SPRITE of the tile path that copies texels one to one (p_cpy, see p_dg)
  -- without the overlap mode starts gs_tile in its copy mode with the pixel rectangle of the sprite (cy_go).
  -- gs_tri_dda and gs_ttile do not start. tt_st is TT_CPC until gs_tile gives o_accept, then TT_CPY until
  -- tle_done. After o_reject the sprite goes to the pixel path as after a reject in TT_CHK (tt_fire_p).
  cy_go       <= '1' when TCOPY and tt_st = TT_IDLE and tt_dec = '1' and tt_empty = '0' and p_cpy = '1' and
                          cy_ne = '1' and p_ovl = '0' and ttr_sel = '1' and p_spr = '1' and tle_busy = '0' else '0';
  -- Tile chain: a triangle of the chain starts gs_tri_dda in the tile mode without the check of gs_tile (the check has
  -- the same result: the same context and the same SCISSOR). It waits until gs_ttile has the copy of the planes of the
  -- triangle before (ln_cwait). The chain ends (tt_fin) if the head of the FIFO is not a vertex write, or if the FIFO
  -- and gs_ttile are empty.
  tt_fire_c   <= '1' when CHAIN and tt_st = TT_CW and ((tt_dec = '1' and tt_empty = '0') or tt_cp = '1') and
                          ln_cwait = '0' else '0';
  ch_end      <= '1' when tt_cnt = 0 and tt_cp = '0' and pend = '0' and
                          ((count > 0 and (hd_feed = '1' or hd_chw = '0')) or (count = 0 and ln_empty = '1')) else '0';
  tt_pend     <= '1' when tt_cnt /= 0 or tt_st /= TT_IDLE else '0';
  -- Setup pipe: a triangle of the chain that the core decided in TT_RUN starts gs_tri_dda as a queued start (tt_pre).
  -- gs_tri_dda gives o_swap when the triangle goes into its raster stage. gs_ttile gets i_pnew at o_swap.
  tt_pre      <= '1' when TT_PIPE and tt_st = TT_RUN and tt_fin = '0' and ti_done = '0' and tt_qs = '0' and
                          ((tt_dec = '1' and tt_empty = '0') or tt_cp = '1') and d_qok = '1' else '0';
  ln_pnew     <= tt_fire_t or d_swap;
  ti_start    <= (use_iip and not skip and not q_use and not qt_c and not tt_c) or qt_old or tt_fire_t or tt_fire_p or
                 tt_pre;
  tt_start    <= (use_iip and tex_ok_c and not qt_c and not tt_c) or qt_old or (tt_fire_p and ttr_sel);
  l_start     <= is_line and not skip;
  nf_c        <= need_frame_read(test_sel, frame_sel, alpha_r(ctx), v_prim.attr(6));
  nz_c        <= '1' when zte_sel = '1' and (test_sel(18 downto 17) = "10" or test_sel(18 downto 17) = "11") else '0';
  zfmt_ok     <= '1' when zbuf_sel(27 downto 24) = x"0" or zbuf_sel(27 downto 24) = x"1" or
                          zbuf_sel(27 downto 24) = x"2" or zbuf_sel(27 downto 24) = x"A" else '0';

  -- Tile chain (CHAIN, PLAN_PERFORMANCE S9a). Rule 7 lets a primitive start only after all writes of the primitive
  -- before. For a chain of tile triangles this is not necessary:
  --   1. After the last tile record of a triangle (ti_done) the state goes from TT_RUN to TT_CW. gs_ttile and gs_tile
  --      still work on the tiles of the triangle.
  --   2. In TT_CW the core takes only vertex writes from the FIFO (pop_ch). Thus FRAME, ZBUF, TEST, ALPHA, SCISSOR,
  --      PRIM, the texture registers and all other values of the context stay. The next record is a triangle with
  --      the same tt_c, the same p_ovl (the rule uses the full texture range for a triangle) and the same values for
  --      gs_tile (p_frame to p_nz).
  --   3. tt_dec of the next triangle: an empty box gives no start. Else gs_tri_dda starts in the tile mode
  --      (tt_fire_c), when gs_ttile has the copy of the planes of the triangle before (ln_cwait = '0').
  --   4. gs_tile checks the address of each tile against the tiles in work (generic CHAIN of gs_tile). Thus a tile of
  --      the next triangle sees the writes of the triangle before.
  --   5. The chain ends (tt_fin = '1') if the head of the FIFO is not a vertex write, or if the FIFO and gs_ttile are
  --      empty. Then gs_tile ends after its last write as before (tle_done).
  -- A sprite (p_spr) does not start a chain: its overlap rule uses its vertices.
  -- Setup pipe (TT_PIPE, PLAN_PERFORMANCE S9b). Without it, the front end takes the vertices of the next triangle only
  -- in TT_CW, after the last record of the triangle before. The pops, the decision (7 clocks) and the setup (about
  -- 30 clocks) are then in series with the raster of each triangle. With TT_PIPE:
  --   1. In TT_RUN the core also takes vertex writes (pop_ch) while gs_tri_dda rasters a triangle of the chain and no
  --      triangle waits in its setup pipe (tt_qs = '0').
  --   2. tt_dec of such a triangle gives a queued start of gs_tri_dda (tt_pre). gs_tri_dda does the setup while it
  --      rasters the triangle before. tt_qs is '1' until o_swap.
  --   3. ti_done of the triangle before keeps the state TT_RUN if tt_qs = '1'. gs_tri_dda starts gs_tri_cov for the
  --      queued triangle and gives o_swap when its planes go to gs_ttile (after o_cwait = '0'). o_swap is i_pnew of
  --      gs_ttile.
  --   4. If gs_tri_dda does not allow a queued start (d_qok = '0': the setup of the triangle before is not complete),
  --      the decided triangle waits (tt_cp). It starts with tt_pre when d_qok = '1' comes before ti_done. Else, and
  --      for a triangle that the core decides in the clock of ti_done, it starts in TT_CW as before.
  -- synthesis translate_off
  p_chk_chain : process (clk)
  begin
    if rising_edge(clk) then
      assert not (CHAIN and (tt_st = TT_CW or (TT_PIPE and tt_st = TT_RUN)) and start_any = '1' and
                  (tt_c = '0' or is_tri = '0'))
        report "gs_core: a primitive of a tile chain is not a tile triangle" severity failure;
      assert not CHAIN or TTILE report "gs_core: CHAIN needs TTILE" severity failure;
      assert not CH_PRIM or CHAIN report "gs_core: CH_PRIM needs CHAIN" severity failure;
      assert not XF_TILE or TILE report "gs_core: XF_TILE needs TILE" severity failure;
      assert not TT_PIPE or (CHAIN and TRI_FIXED) report "gs_core: TT_PIPE needs CHAIN and TRI_FIXED" severity failure;
    end if;
  end process p_chk_chain;
  -- synthesis translate_on

  -- values of the current primitive
  latch : process (clk)
  begin
    if rising_edge(clk) then
      if start_any = '1' then
        pctx   <= ctx;
        p_rgba <= flat_rgba;
        p_z    <= flat_z;
        p_abe  <= v_prim.attr(6);
        p_nf   <= nf_c;
        p_nfo  <= need_frame_read(test_sel, x"00000000" & frame_sel(31 downto 0), alpha_r(ctx), v_prim.attr(6));
        p_nz   <= nz_c;
        p_fst  <= v_prim.attr(8);
        p_lin  <= lin_c;
        p_spr  <= spf_c;
        if is_sprite = '1' and spf_c = '0' then
          if tex_ok_c = '1' then pk <= K_TSP; else pk <= K_SPR; end if;
        elsif is_line = '1' then
          pk <= K_LIN;
        elsif q_use = '1' then
          pk <= K_QTR;
        elsif use_iip = '1' or tt_c = '1' then
          if tex_ok_c = '1' then pk <= K_TTR; else pk <= K_IIP; end if;
        else
          pk <= K_TRI;
        end if;
      end if;
      if qt_new = '1' then pk <= K_QTT; end if;
      -- decision of a textured quad triangle: p_ovl is valid 6 clocks after start_any
      if start_any = '1' and qt_c = '1' then qt_cnt <= 7; elsif qt_cnt /= 0 then qt_cnt <= qt_cnt - 1; end if;
      if i_reset = '1' then qt_cnt <= 0; end if;
      -- tile triangle: decision counter, check state, run state
      -- CH_FAST 2 (KNOWLEDGE K239): a triangle of a chain does not use p_ovl (tt_fire_c, tt_pre). It needs only
      -- tt_empty, and the pipeline of tt_empty has 4 stages (p_tte). Thus tt_dec comes 4 clocks after start_any.
      if start_any = '1' and tt_c = '1' then
        if CHF_DEC and (tt_st = TT_CW or tt_st = TT_RUN) then tt_cnt <= 4; else tt_cnt <= 7; end if;
      elsif tt_cnt /= 0 then
        tt_cnt <= tt_cnt - 1;
      end if;
      case tt_st is
        when TT_IDLE =>
          tt_fin <= '0';
          if tt_tstart = '1' then tt_st <= TT_CHK; end if;
          if cy_go = '1' then tt_st <= TT_CPC; end if;
        when TT_CPC =>
          if tle_acc = '1' then
            tt_st <= TT_CPY;
          elsif tle_rej = '1' then
            tt_st <= TT_IDLE;
          end if;
        when TT_CPY =>
          if tle_done = '1' then tt_st <= TT_IDLE; end if;
        when TT_CHK =>
          if tle_acc = '1' then
            tt_st <= TT_RUN;
          elsif tle_rej = '1' then
            tt_st <= TT_IDLE;
          end if;
        when TT_RUN =>
          -- Setup pipe: a triangle that the core decided in the clock of ti_done starts in TT_CW (tt_cp)
          if TT_PIPE and tt_dec = '1' and tt_empty = '0' and tt_pre = '0' and tt_fin = '0' then tt_cp <= '1'; end if;
          if ti_done = '1' then
            -- Tile chain: a triangle (not a sprite) of the chain waits in TT_CW for the next triangle. With the
            -- setup pipe a queued triangle (tt_qs) stays in TT_RUN.
            if TT_PIPE and tt_qs = '1' then
              null;
            elsif CHAIN and p_spr = '0' then tt_st <= TT_CW; else tt_fin <= '1'; end if;
          end if;
          if tle_done = '1' then tt_st <= TT_IDLE; tt_fin <= '0'; end if;
        when TT_CW =>
          if tt_dec = '1' and tt_empty = '0' and ln_cwait = '1' then tt_cp <= '1'; end if;
          if tt_fire_c = '1' then
            tt_st <= TT_RUN; tt_cp <= '0';
          elsif ch_end = '1' then
            tt_st <= TT_RUN; tt_fin <= '1';
          end if;
      end case;
      if tt_pre = '1' then tt_qs <= '1'; tt_cp <= '0'; end if;
      if d_swap = '1' then tt_qs <= '0'; end if;
      if i_reset = '1' then tt_cnt <= 0; tt_st <= TT_IDLE; tt_fin <= '0'; tt_cp <= '0'; tt_qs <= '0'; end if;
    end if;
  end process;

  -- Tile area of a sprite (TT_SBOX, KNOWLEDGE K196): gs_tile does its checks (FBW, page ranges) with the area that
  -- gs_core gives at the start. SCISSOR is the area for a chain of triangles, because all triangles of the chain
  -- use the check of the first one. A SPRITE does not chain. Thus its area can be the sprite rectangle: floor of
  -- the minimum and ceil of the maximum in pixels, aligned to the tiles of 4 x 2 pixels, clipped to SCISSOR. The
  -- area is larger than the pixel box of gs_tri_dda (ceil16, ceil16m1), thus it holds all tiles of the sprite.
  -- Example: a sprite of 8 pixels in a frame of FBW 1 (64 pixels) with a SCISSOR of 512 pixels. The SCISSOR area
  -- fails check 1 of gs_tile. Other primitives and an empty intersection use SCISSOR.
  -- Limit (KNOWLEDGE K196): a sprite with its right edge on a multiple of 64 pixels (FBW * 64) still fails check
  -- 1. The exact pixel box lets such sprites into the tile path, but then the tile path of a bilinear PSMCT24
  -- sprite gave 2 words with a difference of 1 against the CPU GS (fight frame 10500). Thus the larger box stays.
  -- Empty box of a tile triangle (PLAN_PERFORMANCE K, K146). The rule is the rule of gs_tri_cov (stages C_P1 to C_P5)
  -- and of the CPU GS (raster.cpp, triangle): the box of the vertices minus XYOFFSET, in pixels with ceil (min) and
  -- ceil - 1 (max), clamped to SCISSOR. If the box is empty, the triangle has no pixel. The stages use the record
  -- in each clock. The record and SCISSOR do not change while tt_cnt /= 0 (src_busy stops the FIFO), thus tt_empty
  -- is the value of the primitive at tt_dec (7 clocks after start_any, the pipeline needs 4 clocks).
  -- Only a TRIANGLE (types 3 to 5) uses the rule. A sprite (spf_c) has other vertices.
  p_tte : process (clk)
    variable xmn, xmx, ymn, ymx : signed(19 downto 0);
    variable bx0, bx1, by0, by1 : signed(19 downto 0);
  begin
    if rising_edge(clk) then
      -- stage 1: the coordinates relative to XYOFFSET (1/16 pixel)
      for k in 0 to 2 loop
        te_x(k) <= signed(resize(unsigned(v_prim.v(k).x), 20)) - signed(resize(unsigned(v_prim.ofx), 20));
        te_y(k) <= signed(resize(unsigned(v_prim.v(k).y), 20)) - signed(resize(unsigned(v_prim.ofy), 20));
      end loop;
      te_s <= scissor_sel(58 downto 48) & scissor_sel(42 downto 32) & scissor_sel(26 downto 16) & scissor_sel(10 downto 0);
      if v_prim.ptype = "011" or v_prim.ptype = "100" or v_prim.ptype = "101" then te_tri(1) <= '1'; else te_tri(1) <= '0'; end if;
      if v_prim.ptype = "110" then te_spr(1) <= '1'; else te_spr(1) <= '0'; end if;
      -- stage 2: minimum and maximum
      xmn := te_x(0); xmx := te_x(0); ymn := te_y(0); ymx := te_y(0);
      for k in 1 to 2 loop
        exit when k = 2 and te_spr(1) = '1';   -- a SPRITE has two vertices
        if te_x(k) < xmn then xmn := te_x(k); end if;
        if te_x(k) > xmx then xmx := te_x(k); end if;
        if te_y(k) < ymn then ymn := te_y(k); end if;
        if te_y(k) > ymx then ymx := te_y(k); end if;
      end loop;
      te_minx <= xmn; te_maxx <= xmx; te_miny <= ymn; te_maxy <= ymx;
      te_s2 <= te_s;
      te_tri(2) <= te_tri(1);
      te_spr(2) <= te_spr(1);
      -- stage 3: pixel coordinates (ceil16, ceil16m1 of gs_tri_cov)
      te_cminx <= shift_right(te_minx + 15, 4);
      te_cmaxx <= shift_right(te_maxx - 1, 4);
      te_cminy <= shift_right(te_miny + 15, 4);
      te_cmaxy <= shift_right(te_maxy - 1, 4);
      te_rminx <= shift_right(te_minx, 4);
      te_rmaxx <= shift_right(te_maxx + 15, 4);
      te_rminy <= shift_right(te_miny, 4);
      te_rmaxy <= shift_right(te_maxy + 15, 4);
      te_s3 <= te_s2;
      te_tri(3) <= te_tri(2);
      te_spr(3) <= te_spr(2);
      -- stage 4: max(SCAX0, cminx) > min(SCAX1, cmaxx) is true if one of the four compares is true (the same for Y)
      if te_tri(3) = '1' and
         (te_cminx > te_cmaxx or te_cminx > signed(resize(unsigned(te_s3(21 downto 11)), 20)) or
          signed(resize(unsigned(te_s3(10 downto 0)), 20)) > te_cmaxx or unsigned(te_s3(10 downto 0)) > unsigned(te_s3(21 downto 11)) or
          te_cminy > te_cmaxy or te_cminy > signed(resize(unsigned(te_s3(43 downto 33)), 20)) or
          signed(resize(unsigned(te_s3(32 downto 22)), 20)) > te_cmaxy or unsigned(te_s3(32 downto 22)) > unsigned(te_s3(43 downto 33))) then
        tt_empty <= '1';
      else
        tt_empty <= '0';
      end if;
      -- stage 4: the pixel rectangle of a SPRITE in the SCISSOR area for the copy mode of gs_tile (TCOPY)
      cy_x0 <= te_s3(10 downto 0); cy_x1 <= te_s3(21 downto 11);
      cy_y0 <= te_s3(32 downto 22); cy_y1 <= te_s3(43 downto 33);
      if te_cminx > signed(resize(unsigned(te_s3(10 downto 0)), 20)) then cy_x0 <= std_logic_vector(te_cminx(10 downto 0)); end if;
      if te_cmaxx < signed(resize(unsigned(te_s3(21 downto 11)), 20)) then cy_x1 <= std_logic_vector(te_cmaxx(10 downto 0)); end if;
      if te_cminy > signed(resize(unsigned(te_s3(32 downto 22)), 20)) then cy_y0 <= std_logic_vector(te_cminy(10 downto 0)); end if;
      if te_cmaxy < signed(resize(unsigned(te_s3(43 downto 33)), 20)) then cy_y1 <= std_logic_vector(te_cmaxy(10 downto 0)); end if;
      if te_spr(3) = '1' and
         not (te_cminx > te_cmaxx or te_cminx > signed(resize(unsigned(te_s3(21 downto 11)), 20)) or
              signed(resize(unsigned(te_s3(10 downto 0)), 20)) > te_cmaxx or unsigned(te_s3(10 downto 0)) > unsigned(te_s3(21 downto 11)) or
              te_cminy > te_cmaxy or te_cminy > signed(resize(unsigned(te_s3(43 downto 33)), 20)) or
              signed(resize(unsigned(te_s3(32 downto 22)), 20)) > te_cmaxy or unsigned(te_s3(32 downto 22)) > unsigned(te_s3(43 downto 33))) then
        cy_ne <= '1';
      else
        cy_ne <= '0';
      end if;
      -- stage 4: the tile area for gs_tile (KNOWLEDGE K196). A sprite does not chain (tt_fin after ti_done), thus
      -- the check of gs_tile is valid for this sprite only. Other primitives and an empty intersection use SCISSOR.
      -- the box of the sprite: floor of the minimum and ceil of the maximum (te_rminx etc.), aligned to the tiles
      bx0 := te_rminx(19 downto 2) & "00";
      bx1 := te_rmaxx(19 downto 2) & "11";
      by0 := te_rminy(19 downto 1) & '0';
      by1 := te_rmaxy(19 downto 1) & '1';
      tt_ax0 <= te_s3(10 downto 0); tt_ax1 <= te_s3(21 downto 11);
      tt_ay0 <= te_s3(32 downto 22); tt_ay1 <= te_s3(43 downto 33);
      if TT_SBOX and te_spr(3) = '1' and
         bx0 <= signed(resize(unsigned(te_s3(21 downto 11)), 20)) and bx1 >= signed(resize(unsigned(te_s3(10 downto 0)), 20)) and
         by0 <= signed(resize(unsigned(te_s3(43 downto 33)), 20)) and by1 >= signed(resize(unsigned(te_s3(32 downto 22)), 20)) then
        if bx0 > signed(resize(unsigned(te_s3(10 downto 0)), 20)) then tt_ax0 <= std_logic_vector(bx0(10 downto 0)); end if;
        if bx1 < signed(resize(unsigned(te_s3(21 downto 11)), 20)) then tt_ax1 <= std_logic_vector(bx1(10 downto 0)); end if;
        if by0 > signed(resize(unsigned(te_s3(32 downto 22)), 20)) then tt_ay0 <= std_logic_vector(by0(10 downto 0)); end if;
        if by1 < signed(resize(unsigned(te_s3(43 downto 33)), 20)) then tt_ay1 <= std_logic_vector(by1(10 downto 0)); end if;
      end if;
    end if;
  end process p_tte;

  -- Overlap rule (see the header, PLAN M9a). Stage 1 takes the values of the primitive record and of its context
  -- at start_any (the registers do not change in the clock of the vertex write and in the clock of the record).
  -- Stages 2 to 5 follow in each clock (K43, timing: one small step for each stage). The result is ready 5 clocks
  -- after start_any. p_ovl gets it then. ovl_w stops the texel path for this time. Each stage uses only the
  -- registers of the stage before. Thus a new primitive in this time gives a result of its own values only.
  ovl_pipe : process (clk)
    variable g      : ovl_geo_t;
    variable a0, a1 : unsigned(13 downto 0);
    variable cu, cv : ovl_cr_t;
    variable sx0, sx1, sy0, sy1 : unsigned(15 downto 0);
    variable rx0, rx1, ry0, ry1 : natural range 0 to 2047;
  begin
    if rising_edge(clk) then
      -- stage 1
      if start_any = '1' then
        o1_tex   <= tex_ok_c;
        o1_known <= tex_ok_c and is_sprite and v_prim.attr(8);
        o1_lin   <= lin_c;
        o1_u0    <= unsigned(v_prim.v(0).u);
        o1_u1    <= unsigned(v_prim.v(1).u);
        o1_v0    <= unsigned(v_prim.v(0).v);
        o1_v1    <= unsigned(v_prim.v(1).v);
        o1_tex0  <= tex0_a(ctx);
        o1_clamp <= clamp_a(ctx);
        o1_frame <= frame_sel;
        o1_zbuf  <= zbuf_sel;
        o1_scis  <= scissor_sel;
        o1_zte   <= zte_sel;
        -- SPRITE: the pixels are in floor((min - OF) / 16) to floor((max - OF) / 16) on each axis
        o1_srok  <= '0';
        if is_sprite = '1' and unsigned(v_prim.v(0).x) >= unsigned(v_prim.ofx) and
           unsigned(v_prim.v(1).x) >= unsigned(v_prim.ofx) and unsigned(v_prim.v(0).y) >= unsigned(v_prim.ofy) and
           unsigned(v_prim.v(1).y) >= unsigned(v_prim.ofy) then
          o1_srok <= '1';
        end if;
        sx0 := unsigned(v_prim.v(0).x) - unsigned(v_prim.ofx);
        sx1 := unsigned(v_prim.v(1).x) - unsigned(v_prim.ofx);
        sy0 := unsigned(v_prim.v(0).y) - unsigned(v_prim.ofy);
        sy1 := unsigned(v_prim.v(1).y) - unsigned(v_prim.ofy);
        if sx0 < sx1 then
          o1_sxl <= to_integer(sx0(14 downto 4)); o1_sxh <= to_integer(sx1(14 downto 4));
        else
          o1_sxl <= to_integer(sx1(14 downto 4)); o1_sxh <= to_integer(sx0(14 downto 4));
        end if;
        if sy0 < sy1 then
          o1_syl <= to_integer(sy0(14 downto 4)); o1_syh <= to_integer(sy1(14 downto 4));
        else
          o1_syl <= to_integer(sy1(14 downto 4)); o1_syh <= to_integer(sy0(14 downto 4));
        end if;
      end if;
      -- stage 2: the coordinate before the wrap is in floor(min / 16) - b to floor(max / 16) + b
      o2_tex   <= o1_tex;
      o2_known <= o1_known;
      if o1_u0 < o1_u1 then a0 := o1_u0; a1 := o1_u1; else a0 := o1_u1; a1 := o1_u0; end if;
      if o1_lin = '1' then
        o2_ulo <= to_integer(a0(13 downto 4)) - 1;
        o2_uhi <= to_integer(a1(13 downto 4)) + 1;
      else
        o2_ulo <= to_integer(a0(13 downto 4));
        o2_uhi <= to_integer(a1(13 downto 4));
      end if;
      if o1_v0 < o1_v1 then a0 := o1_v0; a1 := o1_v1; else a0 := o1_v1; a1 := o1_v0; end if;
      if o1_lin = '1' then
        o2_vlo <= to_integer(a0(13 downto 4)) - 1;
        o2_vhi <= to_integer(a1(13 downto 4)) + 1;
      else
        o2_vlo <= to_integer(a0(13 downto 4));
        o2_vhi <= to_integer(a1(13 downto 4));
      end if;
      o2_wms  <= o1_clamp(1 downto 0);
      o2_wmt  <= o1_clamp(3 downto 2);
      o2_minu <= unsigned(o1_clamp(13 downto 4));
      o2_maxu <= unsigned(o1_clamp(23 downto 14));
      o2_minv <= unsigned(o1_clamp(33 downto 24));
      o2_maxv <= unsigned(o1_clamp(43 downto 34));
      if unsigned(o1_tex0(29 downto 26)) > 10 then o2_tw <= 10; else o2_tw <= to_integer(unsigned(o1_tex0(29 downto 26))); end if;
      if unsigned(o1_tex0(33 downto 30)) > 10 then o2_th <= 10; else o2_th <= to_integer(unsigned(o1_tex0(33 downto 30))); end if;
      g := ovl_geo(o1_tex0(25 downto 20));
      o2_tpwl  <= g.pwl;
      o2_tphl  <= g.phl;
      o2_tpr   <= ovl_per_row(o1_tex0(19 downto 14), g.half);
      o2_tbase <= unsigned(o1_tex0(13 downto 5));
      if unsigned(o1_tex0(4 downto 0)) /= 0 then o2_toff <= 1; else o2_toff <= 0; end if;
      -- the frame and the Z buffer: the pages of the scissor rectangle. For a SPRITE: the pages of the part of the
      -- sprite rectangle in the scissor rectangle (OVL_RECT, KNOWLEDGE K161).
      o2_fwr <= ovl_fb_wr(o1_frame);
      o2_zwr <= o1_zte and not o1_zbuf(32);
      rx0 := to_integer(unsigned(o1_scis(10 downto 0)));
      rx1 := to_integer(unsigned(o1_scis(26 downto 16)));
      ry0 := to_integer(unsigned(o1_scis(42 downto 32)));
      ry1 := to_integer(unsigned(o1_scis(58 downto 48)));
      if OVL_RECT and o1_srok = '1' then
        if o1_sxl > rx0 then rx0 := o1_sxl; end if;
        if o1_sxh < rx1 then rx1 := o1_sxh; end if;
        if o1_syl > ry0 then ry0 := o1_syl; end if;
        if o1_syh < ry1 then ry1 := o1_syh; end if;
      end if;
      g := ovl_geo(o1_frame(29 downto 24));
      o2_frlo  <= to_integer(shift_right(to_unsigned(ry0, 11), g.phl));
      o2_frhi  <= to_integer(shift_right(to_unsigned(ry1, 11), g.phl));
      o2_fclo  <= to_integer(shift_right(to_unsigned(rx0, 11), g.pwl));
      o2_fchi  <= to_integer(shift_right(to_unsigned(rx1, 11), g.pwl));
      o2_fpwl  <= g.pwl;
      o2_fphl  <= g.phl;
      o2_fpr   <= ovl_per_row(o1_frame(21 downto 16), g.half);
      o2_fbase <= unsigned(o1_frame(8 downto 0));
      g := ovl_geo("11" & o1_zbuf(27 downto 24));
      o2_zrlo  <= to_integer(shift_right(to_unsigned(ry0, 11), g.phl));
      o2_zrhi  <= to_integer(shift_right(to_unsigned(ry1, 11), g.phl));
      o2_zclo  <= to_integer(shift_right(to_unsigned(rx0, 11), g.pwl));
      o2_zchi  <= to_integer(shift_right(to_unsigned(rx1, 11), g.pwl));
      o2_zpr   <= ovl_per_row(o1_frame(21 downto 16), g.half);
      o2_zbase <= unsigned(o1_zbuf(8 downto 0));
      -- stage 3: the wrap, the pages of the frame and the Z rectangle
      o3_tex   <= o2_tex;
      o3_u     <= ovl_wrap(o2_known, o2_ulo, o2_uhi, o2_wms, o2_tw, o2_minu, o2_maxu);
      o3_v     <= ovl_wrap(o2_known, o2_vlo, o2_vhi, o2_wmt, o2_th, o2_minv, o2_maxv);
      o3_tpwl  <= o2_tpwl;
      o3_tphl  <= o2_tphl;
      o3_tpr   <= o2_tpr;
      o3_tbase <= o2_tbase;
      o3_toff  <= o2_toff;
      o3_fwr   <= o2_fwr;
      o3_zwr   <= o2_zwr;
      o3_fpglo <= o2_frlo * o2_fpr + o2_fclo;
      o3_frlo  <= o2_frlo;
      o3_frhi  <= o2_frhi;
      o3_fclo  <= o2_fclo;
      o3_fchi  <= o2_fchi;
      o3_fpr   <= o2_fpr;
      o3_fpwl  <= o2_fpwl;
      o3_fphl  <= o2_fphl;
      o3_fpghi <= o2_frhi * o2_fpr + o2_fchi;
      o3_zpglo <= o2_zrlo * o2_zpr + o2_zclo;
      o3_zpghi <= o2_zrhi * o2_zpr + o2_zchi;
      o3_fbase <= o2_fbase;
      o3_zbase <= o2_zbase;
      -- stage 4: the pages of the texture (page row * pages in a row + page column)
      o4_tex   <= o3_tex;
      o4_tpglo <= to_integer(shift_right(to_unsigned(o3_v.lo, 10), o3_tphl)) * o3_tpr +
                  to_integer(shift_right(to_unsigned(o3_u.lo, 10), o3_tpwl));
      o4_tpghi <= to_integer(shift_right(to_unsigned(o3_v.hi, 10), o3_tphl)) * o3_tpr +
                  to_integer(shift_right(to_unsigned(o3_u.hi, 10), o3_tpwl));
      o4_tbase <= o3_tbase;
      o4_toff  <= o3_toff;
      o4_fwr   <= o3_fwr;
      o4_zwr   <= o3_zwr;
      o4_fpg   <= o3_fbase + to_unsigned(o3_fpglo mod 512, 9);
      o4_trlo  <= to_integer(shift_right(to_unsigned(o3_v.lo, 10), o3_tphl));
      o4_trhi  <= to_integer(shift_right(to_unsigned(o3_v.hi, 10), o3_tphl));
      o4_tclo  <= to_integer(shift_right(to_unsigned(o3_u.lo, 10), o3_tpwl));
      o4_tchi  <= to_integer(shift_right(to_unsigned(o3_u.hi, 10), o3_tpwl));
      o4_frlo  <= o3_frlo;
      o4_tpr   <= o3_tpr;
      o4_frhi  <= o3_frhi;
      o4_fclo  <= o3_fclo;
      o4_fchi  <= o3_fchi;
      -- the same page grid: the same first page, the same pages in a row and the same page size, the texture starts
      -- at a page, the columns stay in a row and the page numbers stay below 512 (no wrap of the 4 MiB)
      if OVL_RECT and o3_tbase = o3_fbase and o3_toff = 0 and o3_tpr = o3_fpr and o3_tpwl = o3_fpwl and
         o3_tphl = o3_fphl and o3_fchi < o3_fpr and to_integer(o3_fbase) + o3_fpghi < 512 then
        o4_grid <= '1';
      else
        o4_grid <= '0';
      end if;
      o4_fnp   <= ovl_np(o3_fpglo, o3_fpghi, 0);
      o4_zpg   <= o3_zbase + to_unsigned(o3_zpglo mod 512, 9);
      o4_znp   <= ovl_np(o3_zpglo, o3_zpghi, 0);
      -- stage 5: first page and number of pages of the texture. TBP0 is in blocks: a texture that does not start
      -- at a page uses one more page.
      o5_tex   <= o4_tex;
      o5_tpg   <= o4_tbase + to_unsigned(o4_tpglo mod 512, 9);
      o5_tnp   <= ovl_np(o4_tpglo, o4_tpghi, o4_toff);
      o5_fwr   <= o4_fwr;
      o5_zwr   <= o4_zwr;
      o5_fpg   <= o4_fpg;
      if o4_grid = '1' and o4_tchi < o4_tpr and to_integer(o4_tbase) + o4_tpghi < 512 then
        o5_grid <= '1';
      else
        o5_grid <= '0';
      end if;
      if o4_trlo <= o4_frhi and o4_frlo <= o4_trhi and o4_tclo <= o4_fchi and o4_fclo <= o4_tchi then
        o5_hit2 <= '1';
      else
        o5_hit2 <= '0';
      end if;
      o5_fnp   <= o4_fnp;
      o5_zpg   <= o4_zpg;
      o5_znp   <= o4_znp;
      -- result
      ovl_w <= start_any & ovl_w(0 to 3);
      if ovl_w(4) = '1' then
        p_ovl <= ovl_fin;
        p_ovt <= ovl_fin and o5_tex;
        p_cpy <= w_cpy(5);
      end if;
      if i_reset = '1' then
        ovl_w <= (others => '0');
      end if;
    end if;
  end process;
  ovl_res <= (o5_fwr and o5_grid and o5_hit2) or
             (o5_fwr and not o5_grid and ovl_hit(o5_tpg, o5_tnp, o5_fpg, o5_fnp)) or
             (o5_zwr and ovl_hit(o5_tpg, o5_tnp, o5_zpg, o5_znp));

  p_frame <= frame_r(pctx);
  p_zbuf  <= zbuf_r(pctx);
  p_test  <= test_r(pctx);
  p_alpha <= alpha_r(pctx);
  p_fba   <= fba_r(pctx);

  sprite : entity work.gs_sprite
    port map (
      clk        => clk,
      rst        => i_reset,
      i_start    => s_start,
      i_frame    => frame_sel,
      i_scissor  => scissor_sel,
      i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
      i_fba      => '0',
      i_scanmsk  => scanmsk_r,
      i_xyz0     => x"00000000" & v_prim.v(0).y & v_prim.v(0).x,
      i_xyz1     => x"00000000" & v_prim.v(1).y & v_prim.v(1).x,
      i_rgbaq    => x"00000000" & v_prim.v(1).rgba,
      i_tile      => tle_en_c,
      o_rect_valid => tle_rect_v,
      o_rx0       => tle_x0,
      o_rx1       => tle_x1,
      o_ry0       => tle_y0,
      o_ry1       => tle_y1,
      i_tile_rej  => tle_rej,
      i_tile_done => tle_done,
      o_busy     => s_busy,
      o_done     => s_done,
      o_unsup    => s_unsup,
      o_valid    => s_valid,
      i_ready    => src_ready,
      o_addr     => open,
      o_be       => open,
      o_data     => open,
      o_x        => s_x,
      o_y        => s_y
    );

  -- Tile stage (TILE, PLAN_PERFORMANCE S4 part 2). A SPRITE without texture goes to gs_tile, if FRAME has a
  -- format with 32-bit words (PSMCT32, PSMCT24, PSMZ32, PSMZ24), if the Z buffer is not used (ZTE = 0) or has
  -- 32-bit words (PSMZ32, PSMZ24) and if SCANMSK removes no line. gs_sprite gives the rectangle and waits.
  -- gs_tile draws the rectangle through the tile port, or it rejects it (tle_rej, see "Checks" in gs_tile).
  -- Then gs_sprite gives the pixels to the pixel path. The pixel path is empty while gs_tile draws (hazard rule
  -- 7). A page that is not on chip: gs_tile sends a word read on the read port (tle_ld_v). The response is not
  -- used. tle_done makes all lines of the texture cache invalid.
  tle_en_c <= '1' when TILE and s_start = '1' and scanmsk_r(1) = '0' and
                      (frame_sel(29 downto 24) = "000000" or frame_sel(29 downto 24) = "000001" or
                       frame_sel(29 downto 24) = "110000" or frame_sel(29 downto 24) = "110001") and
                      (zte_sel = '0' or zbuf_sel(27 downto 24) = x"0" or zbuf_sel(27 downto 24) = x"1") else '0';
  g_tile : if TILE generate
    u_tile : entity work.gs_tile
      generic map (PIX_SHORT => PIX_SHORT, CHAIN => CHAIN, TCOPY => TCOPY, TILE_RQ => TILE_RQ)
      port map (
        clk => clk, rst => i_reset,
        i_start => tle_start, i_en => '1', i_x0 => tle_sx0, i_x1 => tle_sx1, i_y0 => tle_sy0, i_y1 => tle_sy1,
        i_xmode => tt_tstart, o_accept => tle_acc,
        i_cmode => cy_go, i_tex0 => tex0_a(pctx), i_texa => texa_r, i_sx => cy_sx, i_sy => cy_sy, i_nfo => p_nfo,
        i_xt_valid => xt_valid, o_xt_ready => xt_ready, i_xt_x => xt_x, i_xt_y => xt_y, i_xt_mask => xt_mask,
        i_xt_rgba => xt_rgba, i_xt_z => xt_z, i_xt_end => xt_end,
        o_reject => tle_rej, o_done => tle_done, o_busy => tle_busy, o_live => tle_live,
        i_frame => p_frame, i_zbuf => p_zbuf, i_test => p_test, i_alpha => p_alpha, i_fba => p_fba,
        i_abe => p_abe, i_pabe => pabe_r, i_colclamp => colclamp_r, i_rgba => p_rgba, i_z => p_z,
        i_nf => p_nf, i_nz => p_nz,
        i_quiet => tile_quiet,
        o_tr_valid => tl_tr_v, o_tr_sel => tl_tr_sel, o_tr_addr => tl_tr_addr, i_tr_ready => i_tir_ready,
        i_tr_miss => tl_tr_miss, i_tr_rvalid => tl_tr_rv, i_tr_rdata => i_tir_rdata,
        o_tw_valid => tl_tw_valid, o_tw_sel => tl_tw_sel, o_tw_addr => tl_tw_addr, o_tw_data => tl_tw_data,
        o_tw_be => tl_tw_be, i_tw_ready => i_tiw_ready, i_tw_miss => i_tiw_miss,
        o_ld_valid => tle_ld_v, o_ld_addr => tle_ld_addr, i_ld_ready => tle_ld_rdy, i_ld_rsp => tle_ld_rsp,
        o_cnt_tile => o_ti_tiles, o_cnt_pix => o_ti_pixels);
  end generate g_tile;
  g_notile : if not TILE generate
    tle_rej <= '0'; tle_done <= '0'; tle_busy <= '0'; tle_ld_v <= '0'; tle_ld_addr <= (others => '0');
    tle_acc <= '0'; xt_ready <= '0';
    tl_tr_v <= '0'; tl_tr_sel <= '0'; tl_tr_addr <= (others => '0'); tle_live <= '0';
    tl_tw_valid <= '0'; tl_tw_sel <= '0'; tl_tw_addr <= (others => '0'); tl_tw_data <= (others => '0');
    tl_tw_be <= (others => '0'); o_ti_tiles <= (others => '0'); o_ti_pixels <= (others => '0');
  end generate g_notile;
  -- Early Z test (TT_ZPRE, KNOWLEDGE K263): gs_ttile reads Z tiles through the tile read port in the clocks in which
  -- gs_tile does not send a request. The responses come in the order of the requests: a FIFO keeps the owner of each
  -- request that the port took. A miss flag belongs to the request of the clock before. gs_ttile reads only in a tile
  -- chain with ZTE, ZTST GEQUAL or GREATER and PSMZ32 or PSMZ24, after the start wait of gs_tile (tle_live).
  g_zpre : if TT_ZPRE generate
    type own_t is array (0 to 7) of std_logic;
    signal own : own_t := (others => '0');
    signal ow_wr, ow_rd : natural range 0 to 7 := 0;
    signal zr_pres : std_logic := '0';
  begin
    assert CHAIN and TT_PIPE and TTILE and TILE report "gs_core: TT_ZPRE needs CHAIN, TT_PIPE, TTILE and TILE" severity failure;
    zr_go <= zr_v and not tl_tr_v;
    o_tir_valid <= tl_tr_v or zr_go;
    o_tir_sel   <= tl_tr_sel when tl_tr_v = '1' else '1';
    o_tir_sel2  <= not tl_tr_v;
    -- two addresses: the late tl_tr_v selects only the page register in gs_pcache, not the address (timing)
    o_tir_addr  <= tl_tr_addr;
    o_tir_addr2 <= zr_addr;
    zr_rdy      <= i_tir_ready and zr_go;
    tl_tr_miss  <= i_tir_miss and not zr_pres;
    zr_miss     <= i_tir_miss and zr_pres;
    tl_tr_rv    <= i_tir_rvalid and not own(ow_rd);
    zr_rv       <= i_tir_rvalid and own(ow_rd);
    zp_en <= '1' when tle_live = '1' and p_nz = '1' and p_test(16) = '1' and p_test(18) = '1' and
                      p_zbuf(27 downto 25) = "000" else '0';
    p_own : process (clk)
    begin
      if rising_edge(clk) then
        zr_pres <= zr_go;
        if (tl_tr_v = '1' or zr_go = '1') and i_tir_ready = '1' then
          own(ow_wr) <= zr_go and not tl_tr_v;
          ow_wr <= (ow_wr + 1) mod 8;
        end if;
        if i_tir_rvalid = '1' then
          ow_rd <= (ow_rd + 1) mod 8;
        end if;
        if i_reset = '1' then
          ow_wr <= 0; ow_rd <= 0; zr_pres <= '0';
        end if;
      end if;
    end process p_own;
  end generate g_zpre;
  g_nozpre : if not TT_ZPRE generate
    o_tir_valid <= tl_tr_v; o_tir_sel <= tl_tr_sel; o_tir_addr <= tl_tr_addr; o_tir_sel2 <= '0';
    o_tir_addr2 <= (others => '0');
    tl_tr_miss <= i_tir_miss; tl_tr_rv <= i_tir_rvalid;
    zr_go <= '0'; zr_rdy <= '0'; zr_miss <= '0'; zr_rv <= '0'; zp_en <= '0';
  end generate g_nozpre;

  -- Tile port: gs_tile, or gs_xfer in the tile mode (XF_TILE). gs_tile is idle while a transfer writes, because a
  -- transfer runs only in the quiet state of the core.
  o_tiw_valid <= x_tw_go or tl_tw_valid;
  o_tiw_sel   <= '0' when x_tw_go = '1' else tl_tw_sel;
  o_tiw_addr  <= x_tw_addr when x_tw_go = '1' else tl_tw_addr;
  o_tiw_data  <= x_tw_data when x_tw_go = '1' else tl_tw_data;
  o_tiw_be    <= x_tw_be when x_tw_go = '1' else tl_tw_be;
  tle_ld_rdy <= i_rd_ready;
  tle_ld_rsp <= i_rd_valid and tle_busy;
  tle_start  <= tle_rect_v or tt_tstart or cy_go;
  tle_sx0    <= tt_ax0 when tt_tstart = '1' else cy_x0 when cy_go = '1' else tle_x0;
  tle_sx1    <= tt_ax1 when tt_tstart = '1' else cy_x1 when cy_go = '1' else tle_x1;
  tle_sy0    <= tt_ay0 when tt_tstart = '1' else cy_y0 when cy_go = '1' else tle_y0;
  tle_sy1    <= tt_ay1 when tt_tstart = '1' else cy_y1 when cy_go = '1' else tle_y1;
  -- A read through the read port while gs_tile is busy (page load of gs_tile, page touch of a line fill) has its
  -- response while gs_tile is busy: gs_tile ends only after the last response (tile_quiet).
  tile_quiet <= i_ti_quiet when ld_out = 0 else '0';
  p_ldout : process (clk)
    variable n : natural range 0 to 7;
  begin
    if rising_edge(clk) then
      n := ld_out;
      if tle_busy = '1' and o_rd_valid = '1' and i_rd_ready = '1' and n < 7 then n := n + 1; end if;
      if tle_busy = '1' and i_rd_valid = '1' and n > 0 then n := n - 1; end if;
      ld_out <= n;
      if i_reset = '1' or tle_busy = '0' then ld_out <= 0; end if;
    end if;
  end process p_ldout;

  -- Tile triangle (TTILE, PLAN_PERFORMANCE S5): gs_tri_dda gives tile records, gs_ttile gives the colour and the
  -- Z of each pixel (2 texture lanes), gs_tile draws the tiles (external tile stream). The texture units of the
  -- lanes get the register writes and the CLUT words of the texture unit of the core. They are empty at a write
  -- (rule 7), thus they do the same steps as the unit of the core. A register stage (lq_*) delays all these inputs
  -- by one clock: the lanes do the steps one clock after the core. The first sample of a primitive comes later.
  g_ttile : if TTILE generate
    assert TILE and TRI_FIXED and TEX_LINE and LIN_FIXED and LIN_DIRECT and LIN_SHORT and LIN_FASTSUB and not TEX_HUM
      report "gs_core: TTILE needs TILE, TRI_FIXED, TEX_LINE, LIN_FIXED, LIN_DIRECT, LIN_SHORT and LIN_FASTSUB" severity failure;
    u_ttile : entity work.gs_ttile
      generic map (TEX_COMPACT => TEX_COMPACT, LIN_FIXED => LIN_FIXED, LANES => TT_LANES, CHAIN => CHAIN, CP_EARLY => CHF_COPY, SET_BITS => TT_SET_BITS,
                   PREF => TT_PREF, LOOK => TT_LOOK, SBUF => TT_SBUF, ZPRE => TT_ZPRE, ZPART => TT_ZPART)
      port map (
        clk => clk, rst => i_reset,
        i_tr_valid => dtr_valid, o_tr_ready => dtr_ready, i_tr_x => dtr_x, i_tr_y => dtr_y, i_tr_mask => dtr_mask,
        i_fin => tt_fin, i_pnew => ln_pnew, o_empty => ln_empty, o_cwait => ln_cwait,
        i_pl_o => dpl_o, i_pl_dx => dpl_dx, i_pl_dy => dpl_dy, i_minx => d_minx, i_miny => d_miny,
        i_fst => d_fst, i_tme => ttr_sel, i_lin => p_lin, i_clut => lq_clut, i_tw => d_twc, i_th => d_thc,
        i_reg_we => lq_we, i_reg_addr => lq_addr, i_reg_data => lq_data, i_mem_data => lq_mdata,
        o_ready => ln_ready, o_mem_valid => ln_mvalid,
        i_ctx => pctx_sl, i_tex0 => tex0_p, i_clamp => clamp_p,
        o_fl_valid => ln_fl_valid, o_fl_addr => ln_fl_addr, i_fl_ready => ln_fl_ready, i_fl_rsp => ln_fl_rsp,
        i_fl_data => i_tl_data,
        i_wr_valid => tc_wr, i_wr_addr => o_mem_addr, i_wr2_valid => tc_w2_valid, i_wr2_addr => tc_w2_addr,
        i_inval => ln_inval,
        o_xt_valid => xt_valid, i_xt_ready => xt_ready, o_xt_x => xt_x, o_xt_y => xt_y, o_xt_mask => xt_mask,
        o_xt_rgba => xt_rgba, o_xt_z => xt_z, o_xt_end => xt_end,
        o_ev_pair => open, o_ev_fill => ln_ev_fill, o_ev_wait => ln_ev_wait,
        i_zp_en => zp_en, i_zp_gt => p_test(17), i_zp_z24 => p_zbuf(24), i_zp_psm => "11" & p_zbuf(27 downto 24),
        i_zp_bp => p_zbuf(8 downto 0) & "00000", i_zp_bw => p_frame(21 downto 16),
        o_zr_valid => zr_v, o_zr_addr => zr_addr, i_zr_ready => zr_rdy, i_zr_miss => zr_miss,
        i_zr_rvalid => zr_rv, i_zr_rdata => i_tir_rdata, o_ev_zrej => ln_zrej);
    p_lq : process (clk)
    begin
      if rising_edge(clk) then
        lq_we <= b_we; lq_addr <= b_addr; lq_data <= b_data; lq_mdata <= bdat_r; lq_clut <= ln_clut;
        lq_mvalid <= b_mvalid;
        if cf = CF_WAITB then lq_waitb <= '1'; else lq_waitb <= '0'; end if;
        if i_reset = '1' then lq_we <= '0'; end if;
      end if;
    end process p_lq;
    -- synthesis translate_off
    p_chk_ln : process (clk)
    begin
      if rising_edge(clk) then
        assert not (b_we = '1' and b_ready /= '1')
          report "gs_core: a texture register write while the texture unit is not ready" severity failure;
        assert not (lq_we = '1' and ln_ready /= (ln_ready'range => '1'))
          report "gs_core: a texture register write while a texture lane is not ready" severity failure;
        assert lq_waitb = '0' or ln_mvalid = (ln_mvalid'range => lq_mvalid) or i_reset = '1'
          report "gs_core: the CLUT load of a texture lane is not in step with the texture unit" severity failure;
        assert not (count > 0 and hd_tex = '1' and hd_feed = '1')
          report "gs_core: a texture register is a feed entry" severity failure;
      end if;
    end process p_chk_ln;
    -- synthesis translate_on
  end generate g_ttile;
  g_nottile : if not TTILE generate
    ln_empty <= '1'; ln_cwait <= '0';
    dtr_ready <= '0'; xt_valid <= '0'; xt_end <= '0'; xt_x <= (others => '0'); xt_y <= (others => '0');
    xt_mask <= (others => '0'); xt_rgba <= (others => '0'); xt_z <= (others => '0');
    ln_ready <= (others => '1'); ln_mvalid <= (others => '0'); ln_fl_valid <= (others => '0'); ln_fl_addr <= (others => '0');
    ln_ev_fill <= (others => '0'); ln_ev_wait <= (others => '0');
    zr_v <= '0'; zr_addr <= (others => '0'); ln_zrej <= '0';
  end generate g_nottile;

  g_no_tri : if TRI_FIXED generate
    t_busy_i  <= '0';
    t_done    <= '0';
    tri_valid <= '0';
    tri_x     <= (others => '0');
    tri_y     <= (others => '0');
  end generate g_no_tri;

  g_tri : if not TRI_FIXED generate
  tri : entity work.gs_tri
    port map (
      clk        => clk,
      rst        => i_reset,
      i_start    => t_start,
      i_scissor  => scissor_sel,
      i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
      i_scanmsk  => scanmsk_r,
      i_xyz0     => x"00000000" & v_prim.v(0).y & v_prim.v(0).x,
      i_xyz1     => x"00000000" & v_prim.v(1).y & v_prim.v(1).x,
      i_xyz2     => x"00000000" & v_prim.v(2).y & v_prim.v(2).x,
      i_rgbaq    => x"00000000" & v_prim.v(2).rgba,
      o_busy     => t_busy_i,
      o_done     => t_done,
      o_valid    => tri_valid,
      i_ready    => src_ready,
      o_x        => tri_x,
      o_y        => tri_y,
      o_rgba     => open
    );
  end generate g_tri;

  assert TRI_FIXED or not SPR_FIXED report "gs_core: SPR_FIXED needs TRI_FIXED" severity failure;
  g_dda : if TRI_FIXED generate
    assert not QUAD report "gs_core: TRI_FIXED does not work with QUAD" severity failure;
    u_dda : entity work.gs_tri_dda
      generic map (PIPE => TT_PIPE, SU_FAST => TT_SUFAST, COV2 => TT_COV2 and TT_PIPE, SPAN => TT_SPAN)
      port map (
        clk        => clk,
        rst        => i_reset,
        i_start    => ti_start,
        i_scissor  => scissor_sel,
        i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
        i_scanmsk  => scanmsk_r,
        i_iip      => dv_iip,
        i_fst      => v_prim.attr(8),
        i_tw       => tex0_a(ctx)(29 downto 26),
        i_th       => tex0_a(ctx)(33 downto 30),
        i_xyz0     => dv_xyz0,
        i_xyz1     => dv_xyz1,
        i_xyz2     => dv_xyz2,
        i_rgba0    => dv_c0,
        i_rgba1    => dv_c1,
        i_rgba2    => dv_c2,
        i_st0      => dv_st0,
        i_st1      => dv_st1,
        i_st2      => dv_st2,
        i_q0       => dv_q0,
        i_q1       => dv_q1,
        i_q2       => dv_q2,
        i_uv0      => dv_uv0,
        i_uv1      => dv_uv1,
        i_uv2      => dv_uv2,
        i_box      => spm,
        i_diag     => d_diag,
        o_busy     => ti_busy,
        o_done     => ti_done,
        o_valid    => ti_valid,
        i_ready    => ti_ready,
        o_x        => ti_x,
        o_y        => ti_y,
        o_rgba     => ti_rgba,
        o_z        => ti_z,
        o_tq_ready => stq_ready,
        i_tq_valid => ti_xfer,
        i_tq_x     => ti_x,
        i_tq_y     => ti_y,
        o_tq_valid => stq_ov,
        o_u        => stq_u,
        o_v        => stq_v,
        o_s        => stq_s,
        o_t        => stq_t,
        o_sf       => stq_sf,
        o_tf       => stq_tf,
        o_ev_starve => ti_starve,
        o_ev_step   => pr_step,
        o_ev_rec    => open,
        i_tile      => tt_fire_t or tt_pre,
        i_hold      => ln_cwait,
        o_swap      => d_swap,
        o_qok       => d_qok,
        o_tr_valid  => dtr_valid,
        i_tr_ready  => dtr_ready,
        o_tr_x      => dtr_x,
        o_tr_y      => dtr_y,
        o_tr_mask   => dtr_mask,
        o_pl_o      => dpl_o,
        o_pl_dx     => dpl_dx,
        o_pl_dy     => dpl_dy,
        o_minx      => d_minx,
        o_miny      => d_miny,
        o_fst       => d_fst,
        o_twc       => d_twc,
        o_thc       => d_thc
      );
    ti_over <= '0';
  end generate g_dda;

  g_iip : if not TRI_FIXED generate
  d_swap <= '0';
  d_qok  <= '0';
  pr_step <= '0';
  tri_iip : entity work.gs_tri_iip
    generic map (COV => TRI_COV)
    port map (
      clk        => clk,
      rst        => i_reset,
      i_start    => ti_start,
      i_scissor  => scissor_sel,
      i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
      i_scanmsk  => scanmsk_r,
      i_iip      => v_prim.attr(3),
      i_xyz0     => xyz0,
      i_xyz1     => xyz1,
      i_xyz2     => xyz2,
      i_rgbaq0   => x"00000000" & v_prim.v(0).rgba,
      i_rgbaq1   => x"00000000" & v_prim.v(1).rgba,
      i_rgbaq2   => x"00000000" & v_prim.v(2).rgba,
      o_busy     => ti_busy,
      o_done     => ti_done,
      o_over     => ti_over,
      o_valid    => ti_valid,
      i_ready    => ti_ready,
      o_x        => ti_x,
      o_y        => ti_y,
      o_rgba     => ti_rgba,
      o_z        => ti_z,
      o_ev_starve => ti_starve,
      o_ev_step   => open,
      o_ev_rec    => open
    );
  end generate g_iip;

  ---------------------------------------------------------------------------
  -- Quad port (QUAD): gs_tri_quad draws the triangle as quads. The pixel registers of the context go out with the
  -- quads. They do not change while the primitive is in progress, and the next primitive waits for i_q_idle.
  ---------------------------------------------------------------------------
  g_quad : if QUAD generate
    tq : entity work.gs_tri_quad
      port map (
        clk => clk, rst => i_reset, i_start => tq_start, i_scissor => scissor_sel,
        i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx, i_scanmsk => scanmsk_r,
        i_iip => v_prim.attr(3), i_xyz0 => xyz0, i_xyz1 => xyz1, i_xyz2 => xyz2,
        i_rgbaq0 => x"00000000" & v_prim.v(0).rgba, i_rgbaq1 => x"00000000" & v_prim.v(1).rgba,
        i_rgbaq2 => x"00000000" & v_prim.v(2).rgba,
        o_busy => tq_busy, o_done => open, o_valid => tqo_valid, i_ready => tqo_ready,
        o_x => tqo_x, o_y => tqo_y, o_mask => tqo_mask, o_rgba => tqo_rgba, o_z => tqo_z);
    -- K_QTT: the quads go through gs_tri_qtex (texture), else directly to the quad port
    g_qtex : if QTEX generate
    qtex : entity work.gs_tri_qtex
      generic map (FAST => FAST_FP, COMPACT => true)
      port map (
        clk => clk, rst => i_reset, i_start => qt_new, i_fst => v_prim.attr(8),
        i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
        i_xy0 => v_prim.v(0).y & v_prim.v(0).x, i_xy1 => v_prim.v(1).y & v_prim.v(1).x,
        i_xy2 => v_prim.v(2).y & v_prim.v(2).x,
        i_st0 => v_prim.v(0).t & v_prim.v(0).s, i_st1 => v_prim.v(1).t & v_prim.v(1).s,
        i_st2 => v_prim.v(2).t & v_prim.v(2).s,
        i_q0 => v_prim.v(0).q, i_q1 => v_prim.v(1).q, i_q2 => v_prim.v(2).q,
        i_uv0 => "00" & v_prim.v(0).v & "00" & v_prim.v(0).u, i_uv1 => "00" & v_prim.v(1).v & "00" & v_prim.v(1).u,
        i_uv2 => "00" & v_prim.v(2).v & "00" & v_prim.v(2).u,
        i_tex0 => tex0_a(ctx), i_clamp => clamp_a(ctx), i_texa => texa_r, i_inval => qx_inval,
        i_valid => tqo_valid and ttq_sel, o_ready => qx_ordy, i_x => tqo_x, i_y => tqo_y, i_mask => tqo_mask,
        i_rgba => tqo_rgba, i_z => tqo_z,
        o_valid => qx_valid, i_ready => i_q_ready, o_x => qx_x, o_y => qx_y, o_mask => qx_mask, o_rgba => qx_rgba,
        o_z => qx_z,
        o_m_valid => o_t_valid, o_m_addr => o_t_addr, i_m_ready => i_t_ready, i_m_rsp => i_t_rsp,
        i_m_data => i_t_data, i_m_line => i_t_line, o_busy => qx_busy);
    end generate g_qtex;
    g_noqtex : if not QTEX generate
      qx_ordy <= '1'; qx_valid <= '0'; qx_busy <= '0';
      qx_x <= (others => '0'); qx_y <= (others => '0'); qx_mask <= (others => '0');
      qx_rgba <= (others => '0'); qx_z <= (others => '0');
      o_t_valid <= '0'; o_t_addr <= (others => '0');
    end generate g_noqtex;
    ttq_sel   <= '1' when pk = K_QTT else '0';
    tqo_ready <= qx_ordy when ttq_sel = '1' else i_q_ready;
    o_q_valid <= qx_valid when ttq_sel = '1' else tqo_valid;
    o_q_x     <= qx_x when ttq_sel = '1' else tqo_x;
    o_q_y     <= qx_y when ttq_sel = '1' else tqo_y;
    o_q_mask  <= qx_mask when ttq_sel = '1' else tqo_mask;
    o_q_rgba  <= qx_rgba when ttq_sel = '1' else tqo_rgba;
    o_q_z     <= qx_z when ttq_sel = '1' else tqo_z;
    q_busy    <= tq_busy or qx_busy or not i_q_idle;
    q_hold_s  <= i_q_hold;
    -- gs_texc (K_TSP, K_TTR) does not see the writes of the quad unit: the next textured primitive clears it.
    q_inv     <= q_dirty and (ts_start or tt_start);
    -- The caches of gs_tri_qtex do not see the writes of the core write port and of the other writers (qx_dirty).
    -- The quad writes go to the pages of FRAME, ZBUF and SCISSOR of their context (q_sig). A textured quad
    -- primitive has no texture page in these pages (p_ovl = '0'). Thus a cache line can be old only after a write
    -- of an other writer, or after a quad primitive with other registers than at the last clear (qx_sig).
    q_sig     <= frame_sel & zbuf_sel & scissor_sel;
    q_sdif    <= '1' when q_sig /= qx_sig else '0';
    qx_inval  <= qt_new and (qx_dirty or q_sdif);
    process (clk)
    begin
      if rising_edge(clk) then
        if tq_start = '1' then q_dirty <= '1'; elsif q_inv = '1' then q_dirty <= '0'; end if;
        if qx_inval = '1' then
          qx_dirty <= '0'; qx_sig <= q_sig;
        end if;
        if (o_mem_valid = '1' and i_mem_ready = '1') or i_tc_inval = '1' or
           (tq_start = '1' and qt_new = '0' and q_sdif = '1') then
          qx_dirty <= '1';
        end if;
        if i_reset = '1' then q_dirty <= '0'; qx_dirty <= '1'; end if;
      end if;
    end process;
  end generate g_quad;
  g_noquad : if not QUAD generate
    o_q_valid <= '0'; o_q_x <= (others => '0'); o_q_y <= (others => '0'); o_q_mask <= (others => '0');
    o_q_rgba <= (others => '0'); o_q_z <= (others => '0');
    o_t_valid <= '0'; o_t_addr <= (others => '0');
    tq_busy <= '0'; q_busy <= '0'; q_hold_s <= '0'; q_inv <= '0';
  end generate g_noquad;
  -- A tile write (gs_tile) makes its line invalid in each texture cache (second snoop port). The pixel path is
  -- empty while gs_tile draws, thus the second write port of the core has no write in that time.
  tc_inval_c   <= i_tc_inval or q_inv;
  ln_inval     <= i_tc_inval or q_inv;
  tiw_hs       <= o_tiw_valid and i_tiw_ready;
  tc_w2_valid  <= res2_pop or tiw_hs;
  tc_w2_addr   <= (o_tiw_addr & "000") when tiw_hs = '1' else res_next(59 downto 40);
  o_q_frame    <= p_frame;
  o_q_zbuf     <= p_zbuf;
  o_q_test     <= p_test;
  o_q_alpha    <= p_alpha;
  o_q_abe      <= p_abe;
  o_q_pabe     <= pabe_r;
  o_q_fba      <= p_fba;
  o_q_colclamp <= colclamp_r;

  line : entity work.gs_line
    port map (
      clk        => clk,
      rst        => i_reset,
      i_start    => l_start,
      i_prim     => v_prim.ptype,
      i_iip      => v_prim.attr(3),
      i_scissor  => scissor_sel,
      i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
      i_scanmsk  => scanmsk_r,
      i_xyz0     => xyz0,
      i_xyz1     => l_xyz1,
      i_rgbaq0   => x"00000000" & v_prim.v(0).rgba,
      i_rgbaq    => l_rgbaq,
      o_busy     => l_busy,
      o_done     => l_done,
      o_valid    => l_valid,
      i_ready    => src_ready,
      o_x        => l_x,
      o_y        => l_y,
      o_rgba     => l_rgba,
      o_z        => l_z
    );

  -- Textured sprite: pixel position and texture coordinate. With SPR_FIXED each textured SPRITE goes through
  -- gs_tri_dda (spf_c = '1'): ts_start and the kind K_TSP cannot occur. Thus the unit is not made (PLAN_PERFORMANCE
  -- A2a, KNOWLEDGE K229). Synthesis does not find this alone, because the kind is a register.
  g_no_spr_uv : if SPR_FIXED generate
    ts_busy  <= '0';
    ts_done  <= '0';
    ts_valid <= '0';
    ts_x     <= (others => '0');
    ts_y     <= (others => '0');
    ts_u     <= (others => '0');
    ts_v     <= (others => '0');
    ts_s     <= (others => '0');
    ts_t     <= (others => '0');
    ts_sf    <= (others => '0');
    ts_tf    <= (others => '0');
  end generate g_no_spr_uv;

  g_spr_uv : if not SPR_FIXED generate
  spr_uv : entity work.gs_sprite_uv
    generic map (FAST => FAST_FP)
    port map (
      clk        => clk,
      rst        => i_reset,
      i_start    => ts_start,
      i_fst      => v_prim.attr(8),
      i_scissor  => scissor_sel,
      i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
      i_scanmsk  => scanmsk_r,
      i_xyz0     => x"00000000" & v_prim.v(0).y & v_prim.v(0).x,
      i_xyz1     => x"00000000" & v_prim.v(1).y & v_prim.v(1).x,
      i_uv0      => x"00000000" & "00" & v_prim.v(0).v & "00" & v_prim.v(0).u,
      i_uv1      => x"00000000" & "00" & v_prim.v(1).v & "00" & v_prim.v(1).u,
      i_st0      => v_prim.v(0).t & v_prim.v(0).s,
      i_st1      => v_prim.v(1).t & v_prim.v(1).s,
      i_rgbaq    => v_prim.v(1).q & v_prim.v(1).rgba,
      o_busy     => ts_busy,
      o_done     => ts_done,
      o_valid    => ts_valid,
      i_ready    => ts_ready,
      o_x        => ts_x,
      o_y        => ts_y,
      o_u        => ts_u,
      o_v        => ts_v,
      o_s        => ts_s,
      o_t        => ts_t,
      o_sf       => ts_sf,
      o_tf       => ts_tf
    );
  end generate g_spr_uv;

  -- Textured triangle: gs_tri_iip gives x, y, colour and Z. gs_tri_stq gives the coordinate.
  g_stq : if not TRI_FIXED generate
  stq : entity work.gs_tri_stq
    generic map (FAST => FAST_FP)
    port map (
      clk        => clk,
      rst        => i_reset,
      i_start    => tt_start,
      i_fst      => v_prim.attr(8),
      i_xyoffset => x"0000" & v_prim.ofy & x"0000" & v_prim.ofx,
      i_xy0      => v_prim.v(0).y & v_prim.v(0).x,
      i_xy1      => v_prim.v(1).y & v_prim.v(1).x,
      i_xy2      => v_prim.v(2).y & v_prim.v(2).x,
      i_st0      => v_prim.v(0).t & v_prim.v(0).s,
      i_st1      => v_prim.v(1).t & v_prim.v(1).s,
      i_st2      => v_prim.v(2).t & v_prim.v(2).s,
      i_q0       => v_prim.v(0).q,
      i_q1       => v_prim.v(1).q,
      i_q2       => v_prim.v(2).q,
      i_uv0      => "00" & v_prim.v(0).v & "00" & v_prim.v(0).u,
      i_uv1      => "00" & v_prim.v(1).v & "00" & v_prim.v(1).u,
      i_uv2      => "00" & v_prim.v(2).v & "00" & v_prim.v(2).u,
      o_ready    => stq_ready,
      i_valid    => ti_xfer,
      i_x        => ti_x,
      i_y        => ti_y,
      o_valid    => stq_ov,
      o_u        => stq_u,
      o_v        => stq_v,
      o_s        => stq_s,
      o_t        => stq_t,
      o_sf       => stq_sf,
      o_tf       => stq_tf
    );
  end generate g_stq;

  -- gs_tri_iip may give a pixel to the coordinate unit only if the unit is ready and the FIFO has room.
  -- tq_cnt counts the pixels from the coordinate unit input until the texel stage takes them.
  tq_ok    <= '1' when stq_ready = '1' and tq_cnt < TQ_DEPTH else '0';
  ti_ready <= tq_ok when pk = K_TTR else src_ready;
  ti_xfer  <= ti_valid and tq_ok and ttr_sel;

  tri_q : process (clk)
    variable c : natural range 0 to TQ_DEPTH;
    variable n : natural range 0 to TQ_DEPTH;
  begin
    if rising_edge(clk) then
      if ti_xfer = '1' then
        pi_fifo(pi_wr) <= ti_x & ti_y & ti_rgba & ti_z;
        pi_wr <= (pi_wr + 1) mod TQ_DEPTH;
      end if;
      n := tq_count;
      c := tq_cnt;
      if stq_ov = '1' then
        if p_fst = '1' and p_lin = '0' then
          tq_fifo(tq_wr) <= pi_fifo(pi_rd) & (x"0000" & stq_v) & (x"0000" & stq_u);
        elsif p_fst = '1' then
          tq_fifo(tq_wr) <= pi_fifo(pi_rd) & stq_tf & stq_sf;      -- bilinear filter: the floats s and t
        else
          tq_fifo(tq_wr) <= pi_fifo(pi_rd) & stq_t & stq_s;
        end if;
        tq_wr <= (tq_wr + 1) mod TQ_DEPTH;
        pi_rd <= (pi_rd + 1) mod TQ_DEPTH;
        n := n + 1;
      end if;
      if s0_go = '1' and pk = K_TTR then
        tq_rd <= (tq_rd + 1) mod TQ_DEPTH;
        n := n - 1;
        c := c - 1;
      end if;
      if ti_xfer = '1' then
        c := c + 1;
      end if;
      tq_count <= n;
      tq_cnt   <= c;
      if i_reset = '1' then
        pi_wr    <= 0;
        pi_rd    <= 0;
        tq_wr    <= 0;
        tq_rd    <= 0;
        tq_count <= 0;
        tq_cnt   <= 0;
      end if;
    end if;
  end process;
  tq_head <= tq_fifo(tq_rd);

  -- One source is active. Its kind is latched at the start.
  -- The textured kinds K_TSP and K_TTR give their pixel from the output FIFO of the texel pipeline (o_head).
  ttr_sel   <= '1' when pk = K_TTR else '0';
  src_valid <= s_valid or tri_valid or (ti_valid and not ttr_sel) or l_valid or tx_out_v;
  src_busy  <= s_busy or t_busy_i or ti_busy or l_busy or to_valid or sk_v or ts_busy or tex_busy or q_busy or qt_pend or tt_pend;
  src_nt    <= s_busy or t_busy_i or ti_busy or l_busy or to_valid or sk_v or ts_busy or tex_busy or q_busy or qt_pend;
  src_np    <= s_busy or t_busy_i or l_busy or to_valid or sk_v or ts_busy or tex_busy or q_busy or qt_pend;
  src_x     <= s_x   when pk = K_SPR else tri_x when pk = K_TRI else ti_x when pk = K_IIP else
               o_head(85 downto 75) when (pk = K_TSP or pk = K_TTR) else l_x;
  src_y     <= s_y   when pk = K_SPR else tri_y when pk = K_TRI else ti_y when pk = K_IIP else
               o_head(74 downto 64) when (pk = K_TSP or pk = K_TTR) else l_y;
  src_rgba  <= ti_rgba when pk = K_IIP else l_rgba when pk = K_LIN else
               o_head(31 downto 0) when (pk = K_TSP or pk = K_TTR) else p_rgba;
  src_z     <= ti_z when pk = K_IIP else o_head(63 downto 32) when (pk = K_TSP or pk = K_TTR) else l_z when pk = K_LIN else p_z;

  -- Output stage: the address units keep the addresses of a stalled pixel (clock enable). The kept
  -- address comes from to_x, to_y and the registers of the clock in which the pixel came into the
  -- output stage. t_stall goes only to the clock enable and not through the address calculation (timing).
  -- Skid register: the source gives a pixel if the skid register is empty (src_ready = not sk_v). If the
  -- output stage stops, the pixel goes into the skid register. The output stage takes the skid pixel first.
  -- Thus pix_ready does not go to the sources, and the order of the pixels stays. One pixel in each clock.
  t_stall   <= to_valid and not pix_ready;
  src_ready <= not sk_v;
  in_valid  <= sk_v or src_valid;
  in_x      <= sk_x when sk_v = '1' else src_x;
  in_y      <= sk_y when sk_v = '1' else src_y;
  in_rgba   <= sk_rgba when sk_v = '1' else src_rgba;
  in_z      <= sk_z when sk_v = '1' else src_z;
  ta_en   <= not t_stall;
  ta_x    <= in_x;
  ta_y    <= in_y;

  frame_addr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => '1',
      i_en     => ta_en,
      i_psm    => p_frame(29 downto 24),
      i_bp     => p_frame(8 downto 0) & "00000",
      i_bw     => p_frame(21 downto 16),
      i_x      => ta_x,
      i_y      => ta_y,
      o_valid  => ta_valid,
      o_addr   => ta_addr,
      o_nibble => ta_nibble,
      o_size   => ta_size
    );

  z_addr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => '1',
      i_en     => ta_en,
      i_psm    => "11" & p_zbuf(27 downto 24),
      i_bp     => p_zbuf(8 downto 0) & "00000",
      i_bw     => p_frame(21 downto 16),
      i_x      => ta_x,
      i_y      => ta_y,
      o_valid  => tz_valid,
      o_addr   => tz_addr,
      o_nibble => tz_nibble,
      o_size   => tz_size
    );

  tri_out : process (clk)
  begin
    if rising_edge(clk) then
      if t_stall = '0' then
        to_valid <= in_valid;
        to_x     <= in_x;
        to_y     <= in_y;
        to_rgba  <= in_rgba;
        to_z     <= in_z;
        sk_v     <= '0';
      elsif sk_v = '0' and src_valid = '1' then
        sk_v    <= '1';
        sk_x    <= src_x;
        sk_y    <= src_y;
        sk_rgba <= src_rgba;
        sk_z    <= src_z;
      end if;
      if i_reset = '1' then
        to_valid <= '0';
        sk_v     <= '0';
      end if;
    end if;
  end process;

  -- Issue stage. The primitive has one read plan: reads = frame word and/or Z word.
  reads     <= p_nf or p_nz;
  two       <= p_nf and p_nz;
  can_issue <= '1' when inflight < MAXF and res_count + 2 * inflight <= RES_DEPTH - 2 else '0';
  -- a pixel with the same position as the last pixel waits until all writes are done
  hz        <= '1' when last_v = '1' and to_x = last_x and to_y = last_y and (inflight /= 0 or res_count /= 0) else '0';
  start_ok  <= can_issue and not hz;
  gate      <= '1' when rd_phase = '1' else start_ok;
  req_z     <= '1' when p_nf = '0' or rd_phase = '1' else '0';
  last_req  <= '1' when two = '0' or rd_phase = '1' else '0';
  -- One read port for the pixel reads (frame word, Z word), the texel reads and the CLUT load reads.
  -- Priority: the texel read, then the pixel read. The CLUT load runs while the pipeline is empty
  -- (cf /= CF_IDLE), thus it never asks together with the others.
  -- The responses come in the order of the requests. The FIFO tg keeps the kind of each request
  -- ('1' texel, '0' pixel). A CLUT load response does not use it (cf = CF_FETCH).
  d_rd_valid <= to_valid and gate and reads and not tx_rd;
  o_rd_valid <= d_rd_valid or tx_rd or cf_rd or tle_ld_v;
  d_rd_addr  <= tz_addr(21 downto 2) when req_z = '1' else ta_addr(21 downto 2);
  o_rd_addr  <= d_rd_addr when d_rd_valid = '1' else
                tx_addr when tx_rd = '1' else
                cl_addr(cl_k mod 256) when cf_rd = '1' else
                tle_ld_addr when tle_ld_v = '1' else (others => '0');
  cf_in_fetch <= '1' when cf = CF_FETCH else '0';
  tg_head    <= tg_fifo(tg_rd);
  tex_rsp    <= '1' when i_rd_valid = '1' and cf_in_fetch = '0' and tle_busy = '0' and tg_count > 0 and tg_head = '1' else '0';
  rd_valid_d <= '1' when i_rd_valid = '1' and cf_in_fetch = '0' and tle_busy = '0' and
                         not (tg_count > 0 and tg_head = '1') else '0';
  rd_ok      <= to_valid and gate and reads and i_rd_ready and not tx_rd;
  rd2_take   <= '1' when to_valid = '1' and two = '1' and rd_phase = '0' and start_ok = '1' and tx_rd = '0' and
                         i_rd_ready = '1' and i_rd2_ready = '1' and
                         xf_any = '0' and not (res_count > 0 and res_addr(11 downto 0) = tz_addr(13 downto 2)) else '0';
  o_rd2_valid <= rd2_take;
  o_rd2_addr  <= tz_addr(21 downto 2);
  pix_ready  <= (gate and i_rd_ready and (last_req or rd2_take) and not tx_rd) when reads = '1' else start_ok;
  accept     <= to_valid and pix_ready;
  start_px   <= (rd_ok and not rd_phase) when reads = '1' else accept;

  pf_head <= pf_fifo(pf_rd);

  -- The response of a pixel with 2 reads: the first response is the frame word, the second is the Z word.
  fire    <= rd_valid_d and reads and (not two or rsp_second or pf_head(106));

  -- gs_pixel input: a pixel from the response path, or the pixel of the stage if no read is necessary
  px_valid  <= fire when reads = '1' else accept;
  px_rgba   <= pf_head(105 downto 74) when reads = '1' else to_rgba;
  px_z      <= pf_head(73 downto 42)  when reads = '1' else to_z;
  px_fw     <= pf_head(41 downto 22)  when reads = '1' else ta_addr(21 downto 2);
  px_fsel   <= pf_head(21)            when reads = '1' else ta_addr(1);
  px_zw     <= pf_head(20 downto 1)   when reads = '1' else tz_addr(21 downto 2);
  px_zsel   <= pf_head(0)             when reads = '1' else tz_addr(1);
  px_old_fb <= rsp_hold when two = '1' and pf_head(106) = '0' else
               i_rd_data when (p_nf = '1' and reads = '1') else
               (others => '0');
  px_old_z  <= z2_fifo(z2_rd) when (pf_head(106) = '1' and two = '1') else
               i_rd_data when (p_nz = '1' and reads = '1') else (others => '0');

  pixel : entity work.gs_pixel
    generic map (SHORT => PIX_SHORT)
    port map (
      clk        => clk,
      i_valid    => px_valid,
      i_rgba     => px_rgba,
      i_f        => (others => '0'),
      i_z        => px_z,
      i_old_fb   => px_old_fb,
      i_old_z    => px_old_z,
      i_fb_addr1 => px_fsel,
      i_z_addr1  => px_zsel,
      i_fpsm     => p_frame(29 downto 24),
      i_fbmsk    => p_frame(63 downto 32),
      i_zpsm     => p_zbuf(27 downto 24),
      i_zmsk     => p_zbuf(32),
      i_ate      => p_test(0),
      i_atst     => p_test(3 downto 1),
      i_aref     => p_test(11 downto 4),
      i_afail    => p_test(13 downto 12),
      i_date     => p_test(14),
      i_datm     => p_test(15),
      i_zte      => p_test(16),
      i_ztst     => p_test(18 downto 17),
      i_abe      => p_abe,
      i_a_sel    => p_alpha(1 downto 0),
      i_b_sel    => p_alpha(3 downto 2),
      i_c_sel    => p_alpha(5 downto 4),
      i_d_sel    => p_alpha(7 downto 6),
      i_fix      => p_alpha(39 downto 32),
      i_pabe     => pabe_r,
      i_fba      => p_fba,
      i_colclamp => colclamp_r,
      i_fge      => '0',
      i_fogcol   => (others => '0'),
      o_valid    => po_valid,
      o_fb_we    => po_fb_we,
      o_fb_data  => po_fb_data,
      o_fb_be    => po_fb_be,
      o_z_we     => po_z_we,
      o_z_data   => po_z_data,
      o_z_be     => po_z_be
    );

  -- Read bookkeeping, pixels in the read phase, delay of the addresses along gs_pixel, credit counter
  pipe : process (clk)
    variable inf : natural range 0 to MAXF;
  begin
    if rising_edge(clk) then
      if rd_ok = '1' then
        n_reads <= n_reads + 1;
        if two = '1' and rd_phase = '0' and rd2_take = '0' then
          rd_phase <= '1';
        else
          rd_phase <= '0';
        end if;
      end if;
      if start_px = '1' then
        last_v <= '1';
        last_x <= to_x;
        last_y <= to_y;
        if reads = '1' then
          pf_fifo(pf_wr) <= rd2_take & to_rgba & to_z & ta_addr(21 downto 2) & ta_addr(1) & tz_addr(21 downto 2) & tz_addr(1);
          pf_wr <= (pf_wr + 1) mod MAXF;
        end if;
      end if;
      if start_any = '1' then
        last_v <= '0';
      end if;
      -- responses
      if reads = '1' and rd_valid_d = '1' then
        if two = '1' and rsp_second = '0' and pf_head(106) = '0' then
          rsp_hold   <= i_rd_data;
          rsp_second <= '1';
        else
          rsp_second <= '0';
        end if;
      end if;
      if fire = '1' then
        pf_rd <= (pf_rd + 1) mod MAXF;
        if two = '1' and pf_head(106) = '1' then
          z2_rd <= (z2_rd + 1) mod MAXF;
        end if;
      end if;
      if i_rd2_valid = '1' then
        z2_fifo(z2_wr) <= i_rd2_data;
        z2_wr <= (z2_wr + 1) mod MAXF;
      end if;
      -- delay of the addresses along gs_pixel
      dly_valid(1) <= px_valid;
      dly_fw(1)    <= px_fw;
      dly_zw(1)    <= px_zw;
      for i in 2 to PIX_LAT loop
        dly_valid(i) <= dly_valid(i - 1);
        dly_fw(i)    <= dly_fw(i - 1);
        dly_zw(i)    <= dly_zw(i - 1);
      end loop;
      -- credit counter: a pixel counts from the start to the result FIFO
      inf := inflight;
      if start_px = '1' then
        inf := inf + 1;
      end if;
      if po_valid = '1' then
        inf := inf - 1;
      end if;
      inflight <= inf;
      if i_reset = '1' then
        pf_wr      <= 0;
        pf_rd      <= 0;
        z2_wr      <= 0;
        z2_rd      <= 0;
        rd_phase   <= '0';
        rsp_second <= '0';
        last_v     <= '0';
        inflight   <= 0;
        n_reads    <= (others => '0');
      end if;
    end if;
  end process;

  -- Result FIFO: 0 to 2 writes of a pixel (frame word, Z word), then the write port. The first write goes to
  -- the entry res_wr, the second to the entry res_wr + 1 (two banks, as the FIFO of the register writes).
  rp0_v    <= po_valid and (po_fb_we or po_z_we);
  rp0_d    <= ("00" & dly_fw(PIX_LAT) & be_to_nm(po_fb_be) & po_fb_data) when po_fb_we = '1' else
              ("01" & dly_zw(PIX_LAT) & be_to_nm(po_z_be) & po_z_data);
  rp1_v    <= po_valid and po_fb_we and po_z_we;
  rp1_same <= '1' when dly_fw(PIX_LAT) = dly_zw(PIX_LAT) else '0';
  rp1_d    <= rp1_same & '1' & dly_zw(PIX_LAT) & be_to_nm(po_z_be) & po_z_data;
  res_odd  <= '1' when res_wr mod 2 = 1 else '0';
  res_half <= res_wr / 2;
  rb0_we   <= rp0_v when res_odd = '0' else rp1_v;
  rb0_d    <= rp0_d when res_odd = '0' else rp1_d;
  rb0_a    <= res_half when res_odd = '0' else (res_half + 1) mod (RES_DEPTH / 2);
  rb1_we   <= rp0_v when res_odd = '1' else rp1_v;
  rb1_d    <= rp0_d when res_odd = '1' else rp1_d;

  res_bank0 : process (clk)
  begin
    if rising_edge(clk) then
      if rb0_we = '1' then
        res_b0(rb0_a) <= rb0_d;
      end if;
    end if;
  end process;

  res_bank1 : process (clk)
  begin
    if rising_edge(clk) then
      if rb1_we = '1' then
        res_b1(res_half) <= rb1_d;
      end if;
    end if;
  end process;

  result : process (clk)
    variable wp   : natural range 0 to RES_DEPTH - 1;
    variable cnt  : natural range 0 to RES_DEPTH;
  begin
    if rising_edge(clk) then
      cnt := res_count;
      wp  := res_wr;
      if po_valid = '1' and po_fb_we = '1' then
        wp  := (wp + 1) mod RES_DEPTH;
        cnt := cnt + 1;
      end if;
      if po_valid = '1' and po_z_we = '1' then
        wp  := (wp + 1) mod RES_DEPTH;
        cnt := cnt + 1;
      end if;
      res_wr <= wp;
      if res2_pop = '1' then
        res_rd <= (res_rd + 2) mod RES_DEPTH;
        cnt := cnt - 2;
      elsif res_pop = '1' then
        res_rd <= (res_rd + 1) mod RES_DEPTH;
        cnt := cnt - 1;
      end if;
      -- synthesis translate_off
      assert not (res2_pop = '1' and res_pop = '0')
        report "gs_core: i_mem2_ready without a handshake of the write port" severity failure;
      -- synthesis translate_on
      res_count <= cnt;
      if i_reset = '1' then
        res_wr    <= 0;
        res_rd    <= 0;
        res_count <= 0;
      end if;
    end if;
  end process;

  res_head    <= res_b1(res_rd / 2) when res_rd mod 2 = 1 else res_b0(res_rd / 2);
  res_addr    <= res_head(59 downto 40);
  res_nm      <= res_head(39 downto 32);
  res_data    <= res_head(31 downto 0);
  -- Second write port (DUAL_WR): the entry after the head. The request is '1' if the head is a frame word and the
  -- next entry is a Z word. Then the two words are the two writes of one pixel. The request is '0' if the two
  -- words have the same address (bit 61 of the entry: the frame and the Z buffer are the same pages). The
  -- port is not used in the overlap mode (direct texel reads) and not during an IMAGE transfer. The texture
  -- cache gets the handshake of the port (second snoop).
  res_next    <= res_b1(res_rd / 2) when res_rd mod 2 = 0 else res_b0((res_rd / 2 + 1) mod (RES_DEPTH / 2));
  res2_v      <= '1' when DUAL_WR and res_count >= 2 and p_ovl = '0' and
                          res_head(60) = '0' and res_next(61 downto 60) = "01" else '0';
  res2_pop     <= res2_v and i_mem2_ready;
  o_mem2_valid <= res2_v;
  o_mem2_addr  <= res_next(59 downto 40);
  o_mem2_nmask <= res_next(39 downto 32);
  o_mem2_be    <= nm_to_be(res_next(39 downto 32));
  o_mem2_data  <= res_next(31 downto 0);
  -- an IMAGE transfer runs only with an empty result FIFO, thus res_count is sufficient
  o_mem_z      <= res_head(60) when DUAL_WR and res_count /= 0 else '0';
  -- synthesis translate_off
  assert not (rising_edge(clk) and xf_count > 0 and res_count > 0 and i_reset = '0')
    report "gs_core: IMAGE write and pixel write together" severity failure;
  -- synthesis translate_on
  -- Write port: the IMAGE transfer has priority. It runs only when no pixel write is in the pipeline.
  xf_head     <= xf_fifo(xf_rd);
  o_mem_valid_i <= '1' when res_count > 0 or xf_count > 0 else '0';
  o_mem_addr_i  <= xf_head(59 downto 40) when xf_count > 0 else res_addr;
  o_mem_valid   <= o_mem_valid_i;
  o_mem_addr    <= o_mem_addr_i;
  o_mem_nmask_i <= xf_head(39 downto 32) when xf_count > 0 else res_nm;
  o_mem_nmask <= o_mem_nmask_i;
  o_mem_be    <= nm_to_be(xf_head(39 downto 32)) when xf_count > 0 else nm_to_be(res_nm);
  o_mem_data_i <= xf_head(31 downto 0) when xf_count > 0 else res_data;
  o_mem_data  <= o_mem_data_i;
  xf_pop      <= '1' when xf_count > 0 and i_mem_ready = '1' else '0';
  res_pop     <= '1' when res_count > 0 and xf_count = 0 and i_mem_ready = '1' else '0';

  ----------------------------------------------------------------------------
  -- IMAGE transfer, host to local (gs_xfer)
  ----------------------------------------------------------------------------
  x_we   <= pop_r when pop_reg = x"53" else '0';
  x_data <= img_fifo(rd_ptr) when hd_img = '1' else x"0000000000000000" & pop_data;

  xfer : entity work.gs_xfer
    generic map (GROUP4 => XF_GROUP, TILE32 => XF_TILE)
    port map (
      clk         => clk,
      rst         => i_reset,
      i_bitbltbuf => bltbuf_r,
      i_trxpos    => trxpos_r,
      i_trxreg    => trxreg_r,
      i_trxdir_we => x_we,
      i_trxdir    => pop_data(1 downto 0),
      i_img_valid => pop_feed_ok,
      i_img_half  => hd_hw,
      i_img_data  => x_data,
      o_img_ready => x_ready,
      o_wr_valid  => x_wv,
      o_wr_addr   => x_waddr,
      o_wr_data   => x_wdata,
      o_wr_mask   => x_wmask,
      o_busy      => open,
      o_done      => open,
      o_tw_valid  => x_tw_valid,
      o_tw_addr   => x_tw_addr,
      o_tw_data   => x_tw_data,
      o_tw_be     => x_tw_be,
      i_tw_ready  => x_tw_rdy,
      i_tw_miss   => i_tiw_miss,
      o_tw_busy   => x_tw_busy
    );
  -- IMAGE transfer through the tile port (XF_TILE). gs_pcache writes a tile in the first clock without a word write
  -- in its write stage. A word write that is still in the FIFO of the core or in the arbiter is not in that stage.
  -- Thus a tile write goes only when the FIFO is empty, and after a word write only when the memory is quiet
  -- (i_ti_quiet). xt_dirty keeps xf_quiet at '0' until gs_pcache has the last tile write in its store.
  x_tw_go  <= '1' when XF_TILE and x_tw_valid = '1' and xf_count = 0 and x_wv = '0' and
                       (xt_run = '1' or i_ti_quiet = '1') else '0';
  x_tw_rdy <= i_tiw_ready and x_tw_go;
  p_xt : process (clk)
  begin
    if rising_edge(clk) then
      if x_tw_go = '1' and i_tiw_ready = '1' then
        xt_run <= '1'; xt_dirty <= '1';
      end if;
      if x_wv = '1' or xf_count /= 0 then xt_run <= '0'; end if;
      if xt_dirty = '1' and x_tw_busy = '0' and x_tw_go = '0' and i_ti_quiet = '1' then xt_dirty <= '0'; end if;
      if i_reset = '1' then xt_run <= '0'; xt_dirty <= '0'; end if;
    end if;
  end process;

  -- FIFO of the transfer writes: the write port can stop (i_mem_ready), gs_xfer cannot.
  -- A quadword goes into gs_xfer only if the FIFO has at most XF_ROOM entries. gs_xfer then has
  -- at most 43 pixels (a buffer of 160 bits of 4-bit pixels and 3 stages) to write. With XF_GROUP the buffer has
  -- 192 bits: at most 51 writes.
  xf_proc : process (clk)
    variable wp  : natural range 0 to XF_DEPTH - 1;
    variable cnt : natural range 0 to XF_DEPTH;
  begin
    if rising_edge(clk) then
      wp  := xf_wr;
      cnt := xf_count;
      if x_wv = '1' then
        xf_fifo(wp) <= x_waddr & x_wmask & x_wdata;
        wp  := (wp + 1) mod XF_DEPTH;
        cnt := cnt + 1;
        n_xfer_wr <= n_xfer_wr + 1;
      end if;
      xf_wr <= wp;
      if xf_pop = '1' then
        xf_rd <= (xf_rd + 1) mod XF_DEPTH;
        cnt   := cnt - 1;
      end if;
      xf_count <= cnt;
      if cnt > 0 then xf_any <= '1'; else xf_any <= '0'; end if;
      -- clocks since the last event of the transfer unit: after 7 clocks without an event it has no pixel in the pipeline
      if pop_feed_ok = '1' or x_wv = '1' or x_we = '1' then
        xq <= 0;
      elsif xq < 7 then
        xq <= xq + 1;
      end if;
      if pop_feed_ok = '1' and hd_img = '1' then
        n_img_qw <= n_img_qw + 1;
      end if;
      if i_reset = '1' then
        xf_wr     <= 0;
        xf_rd     <= 0;
        xf_count  <= 0;
        xq        <= 7;
        n_img_qw  <= (others => '0');
        n_xfer_wr <= (others => '0');
      end if;
    end if;
  end process;
  xf_quiet <= '1' when xq = 7 and xf_count = 0 and (not XF_TILE or (x_tw_busy = '0' and xt_dirty = '0')) else '0';

  ----------------------------------------------------------------------------
  -- Texture unit (gs_texture) with a memory of fixed latency 1 clock.
  -- The read port of the core has a variable latency, the texture unit has none. The core does:
  --  - Texel: the core reads the word in advance (texel pipeline) and gives it to the unit at the
  --    clock where the unit needs it (wdel). The unit has its own address unit. It asks for the
  --    same word. This request is not used.
  --  - Bilinear filter (TEX1 MMAG = 1): the unit reads 4 words (4 beats). Beat k of a sample that the unit
  --    takes at clock edge n shows its address after clock edge n + 15 + k. The word must be on i_mem_data
  --    after clock edge n + 16 + k. The core pops 4 words in 4 consecutive clocks from the edge n. It uses
  --    the tap wdel(17) in place of wdel(4).
  --  - CLUT load: a second gs_clut ("shadow") gets the same writes. It gives the addresses of
  --    the load. The core reads all words, then gives the write to the texture unit. The
  --    texture unit then loads the CLUT with the kept words, 1 clock after each request.
  ----------------------------------------------------------------------------
  pctx_sl <= '1' when pctx = 1 else '0';
  ln_clut <= '1' when cf = CF_WAITB else '0';
  cf_send <= '1' when cf = CF_SENDB and b_ready = '1' else '0';
  -- A texture register is not a feed entry (hd_feed = 0). Thus pop_reg_ok is the pop of it. This keeps the
  -- state of gs_xfer (pop_feed_ok) off the path to the texture units.
  b_we    <= (pop_reg_ok and hd_tex and not hd_clutwr) or cf_send;
  b_addr  <= cf_reg  when cf = CF_SENDB else pop_reg;
  b_data  <= cf_data when cf = CF_SENDB else pop_data;
  -- word for the texture unit: the CLUT word, the word of a bilinear beat (17 clocks) or the texel word (4 clocks)
  b_mdata <= bdat_r  when cf = CF_WAITB else wdel(4);
  bs_valid <= inj;
  -- LIN_DIRECT: the words of a bilinear item go with the item (tap 1). The side FIFO LQ holds the fractions,
  -- the low address bits and the nibble bits of each bilinear item from the address unit to the injection.
  b_mquad  <= w_fifo(w_rd) when LIN_DIRECT and LIN_SHORT else wq(1) when LIN_DIRECT else wq(WDEL_N);
  lq_head  <= lq_fifo(lq_rd);

  tex : entity work.gs_texture
    generic map (MEM_LATENCY => 1, LINEAR => true, KEEP_CBP => true, QUAD => true, LIN_COMPACT => TEX_COMPACT, LIN_FIXED => LIN_FIXED,
                 LIN_DIRECT => LIN_DIRECT, LIN_SHORT => LIN_SHORT)  -- CSR RESET keeps CBP0 and CBP1 (O12)
    port map (
      clk         => clk,
      rst         => i_reset,
      i_reg_we    => b_we,
      i_reg_addr  => b_addr,
      i_reg_data  => b_data,
      o_ready     => b_ready,
      i_valid     => bs_valid,
      i_ctx       => pctx_sl,
      i_fst       => p_fst,
      i_fstf      => p_fst,
      i_u         => m1_head(15 downto 0),
      i_v         => m1_head(47 downto 32),
      i_s         => m1_head(31 downto 0),
      i_t         => m1_head(63 downto 32),
      i_r         => m1_head(103 downto 96),
      i_g         => m1_head(111 downto 104),
      i_b         => m1_head(119 downto 112),
      i_a         => m1_head(127 downto 120),
      o_valid     => b_ov,
      o_r         => b_r,
      o_g         => b_g,
      o_b         => b_b,
      o_a         => b_a,
      o_mem_valid => b_mvalid,
      o_mem_addr  => b_maddr,
      i_mem_data  => b_mdata,
      i_mem_quad  => b_mquad,
      i_lin_fx    => lq_head(75 downto 44),
      i_lin_fy    => lq_head(43 downto 12),
      i_lin_alo   => lq_head(11 downto 4),
      i_lin_nib   => lq_head(3 downto 0),
      o_conflict  => open,
      o_dec_valid => open,
      o_dec_load  => open,
      o_mix       => b_mix
    );

  a_tex0_we <= '1' when pop_r = '1' and (pop_reg = x"06" or pop_reg = x"07") else '0';
  a_tex2_we <= '1' when pop_r = '1' and (pop_reg = x"16" or pop_reg = x"17") else '0';
  a_clut_we <= '1' when pop_r = '1' and pop_reg = x"1C" else '0';

  shadow : entity work.gs_clut
    generic map (MEM_LATENCY => 1, DEBUG_PORT => false, KEEP_CBP => true)  -- same decisions as the clut of tex
    port map (
      clk          => clk,
      rst          => i_reset,
      i_tex0_we    => a_tex0_we,
      i_tex0       => pop_data,
      i_tex2_we    => a_tex2_we,
      i_tex2       => pop_data,
      i_texclut_we => a_clut_we,
      i_texclut    => pop_data,
      o_ready      => a_ready,
      o_dec_valid  => a_dec_valid,
      o_dec_load   => a_dec_load,
      o_done       => a_done,
      o_mem_valid  => a_mvalid,
      o_mem_addr   => a_maddr,
      i_mem_data   => (others => '0'),
      i_lk_four    => '0',
      i_lk_csa     => "0000",
      i_lk_idx     => x"00",
      o_lk_data    => open,
      o_wr_valid   => open,
      o_wr_slot    => open,
      o_wr_data    => open,
      i_dbg_addr   => (others => '0'),
      o_dbg_data   => open
    );

  -- CLUT load sequence. A write of TEX0 or TEX2 goes to the shadow unit first.
  --   CF_DEC     the shadow unit gives its decision (one clock after the write).
  --   CF_COLLECT the shadow unit gives the addresses (one in each clock). The core keeps them.
  --   CF_FETCH   the core reads the words, the responses come in the order of the requests.
  --   CF_SENDB   the core gives the write to the texture unit.
  --   CF_WAITB   the texture unit loads. The core gives the word of each request 1 clock later.
  cf_rd <= '1' when cf = CF_FETCH and cl_k < cl_n else '0';

  cf_proc : process (clk)
  begin
    if rising_edge(clk) then
      case cf is
        when CF_IDLE =>
          if pop_r = '1' and hd_clutwr = '1' then
            cf_reg  <= pop_reg;
            cf_data <= pop_data;
            cf      <= CF_DEC;
          end if;
        when CF_DEC =>
          if a_dec_valid = '1' then
            if a_dec_load = '1' then
              cl_n <= 0;
              cf   <= CF_COLLECT;
              n_clut_ld <= n_clut_ld + 1;
            else
              cf   <= CF_SENDB;
            end if;
          end if;
        when CF_COLLECT =>
          if a_mvalid = '1' then
            cl_addr(cl_n mod 256) <= a_maddr;
            cl_n <= cl_n + 1;
          end if;
          if a_done = '1' then
            cl_k <= 0;
            cl_m <= 0;
            if cl_n = 0 then
              cf <= CF_SENDB;
            else
              cf <= CF_FETCH;
            end if;
          end if;
        when CF_FETCH =>
          if cf_rd = '1' and i_rd_ready = '1' then
            cl_k <= cl_k + 1;
            n_reads_x <= n_reads_x + 1;
          end if;
          if i_rd_valid = '1' then
            cl_data(cl_m mod 256) <= i_rd_data;
            cl_m <= cl_m + 1;
            if cl_m + 1 = cl_n then
              cf <= CF_SENDB;
            end if;
          end if;
        when CF_SENDB =>
          if b_ready = '1' then
            cl_kb <= 0;
            cf    <= CF_WAITB;
          end if;
        when CF_WAITB =>
          if b_mvalid = '1' then
            bdat_r <= cl_data(cl_kb mod 256);
            cl_kb  <= cl_kb + 1;
          end if;
          if b_ready = '1' then
            cf <= CF_IDLE;
          end if;
      end case;
      -- the texel reads are counted here too
      if tx_rd = '1' and i_rd_ready = '1' then
        n_reads_x <= n_reads_x + 1;
      end if;
      if i_reset = '1' then
        cf        <= CF_IDLE;
        n_clut_ld <= (others => '0');
        n_reads_x <= (others => '0');
      end if;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- Texel pipeline. One item for each textured pixel (position, colour, Z, coordinate).
  --  S0   an item enters (from gs_sprite_uv or from the FIFO of the triangle path). The core keeps it in M1.
  --       The address unit (gs_tex, a copy of the one in gs_texture) gives the texel address. For the bilinear
  --       filter the unit is gs_texlin_addr (a copy too): it gives 4 addresses, and S0 takes an item at most
  --       every 4 clocks. The item of a bilinear sample with FST holds the floats s and t.
  --  AQ   FIFO of the quads (one quad of word addresses for each item: 4 lanes for a bilinear item, else lane 0).
  --  TC   the texture cache gs_texc gives the 4 words of a quad in one clock. Its misses read the memory through
  --       the read port (the pixel reads have priority).
  --  W    FIFO of the word quads. An item and its words go to the texture unit (gs_texture) together. The unit
  --       has a memory of fixed latency. The core gives the word with the delay wdel (4 clocks). The 4 words of a
  --       bilinear item go 17 clocks later, one in each clock.
  --       The own address unit of gs_texture gives the same address. Its read request is not used.
  --  M2   positions of the items in the texture unit. The result colour and the position go to O.
  --  O    FIFO of the result pixels. They go to the pixel path (src_valid) with back pressure.
  -- Credits: pc counts the items from S0 to the texture unit (at most PCMAX, or PC_LIN for the bilinear
  -- filter). oc counts the items from the texture unit until the pixel path takes them (at most OD, or OD_LIN
  -- for the bilinear filter: the unit has up to 21 samples).
  -- Hazard rule of the texture: the primitive start waits until all pixels of the earlier primitives are
  -- written (rule 7). Within a primitive, a texture that does not overlap the frame buffer or the Z buffer
  -- (p_ovl = '0') needs no more. If the ranges can overlap (p_ovl = '1'), the word scoreboard holds a texel read
  -- while an earlier pixel of the primitive has a write to the same word that the write port did not take
  -- (see "Word scoreboard" in the header and the label "Word scoreboard" below).
  -- The scoreboard gates the decision of the texture cache (input i_go of gs_texc). The snoop of gs_texc makes
  -- the line of each write invalid before the scoreboard frees its entry, thus a hit is the current word.
  ----------------------------------------------------------------------------
  -- The bilinear address unit gives the 4 addresses of a sample in one clock and takes one sample in each clock.
  pc_lim   <= PC_LIN when p_lin = '1' else PCMAX;
  od_lim   <= OD_LIN when p_lin = '1' else OD;
  s0_ok    <= '1' when pc < pc_lim and (p_ovl = '0' or sb_full = '0') and ovl_w = "00000" else '0';
  s0_valid <= ts_valid when pk = K_TSP else '1' when (pk = K_TTR and tq_count > 0) else '0';
  s0_go    <= s0_valid and s0_ok;
  ts_ready <= s0_ok when pk = K_TSP else '0';
  s0_item  <= (ts_x & ts_y & p_rgba & p_z & x"0000" & ts_v & x"0000" & ts_u) when (pk = K_TSP and p_fst = '1' and p_lin = '0') else
              (ts_x & ts_y & p_rgba & p_z & ts_tf & ts_sf) when (pk = K_TSP and p_fst = '1') else
              (ts_x & ts_y & p_rgba & p_z & ts_t & ts_s) when pk = K_TSP else
              tq_head;
  -- note: the item layout is x (149..139), y (138..128), colour (127..96), Z (95..64), b (63..32), a (31..0)
  m1_head  <= m1_fifo(m1_rd);
  tex0_p   <= tex0_a(pctx);
  clamp_p  <= clamp_a(pctx);

  atx : entity work.gs_tex
    port map (
      clk      => clk,
      i_valid  => s0_go and not p_lin,
      i_fst    => p_fst,
      i_u      => s0_item(15 downto 0),
      i_v      => s0_item(47 downto 32),
      i_s      => s0_item(31 downto 0),
      i_t      => s0_item(63 downto 32),
      i_tex0   => tex0_p,
      i_clamp  => clamp_p,
      o_valid  => ax_valid,
      o_x      => open,
      o_y      => open,
      o_addr   => ax_addr,
      o_nibble => open,
      o_size   => open
    );

  -- Bilinear filter: the second address unit gives the 4 addresses of an item in 4 consecutive clocks.
  -- With FST the item holds the floats s and t (not u and v), thus i_fstf is p_fst.
  assert not LIN_FASTSUB or LIN_DIRECT report "gs_core: LIN_FASTSUB needs LIN_DIRECT" severity failure;

  alx : entity work.gs_texlin_addr
    generic map (QUAD => true, FASTSUB => LIN_FASTSUB)
    port map (
      clk      => clk,
      i_valid  => s0_go and p_lin,
      i_fst    => p_fst,
      i_fstf   => p_fst,
      i_u      => s0_item(15 downto 0),
      i_v      => s0_item(47 downto 32),
      i_s      => s0_item(31 downto 0),
      i_t      => s0_item(63 downto 32),
      i_tex0   => tex0_p,
      i_clamp  => clamp_p,
      i_side   => "0",
      o_valid  => al_valid,
      o_k      => open,
      o_x      => open,
      o_y      => open,
      o_addr   => al_addr,
      o_nibble => open,
      o_size   => open,
      o_fx     => al_fx,
      o_fy     => al_fy,
      o_side   => open,
      o_quad_addr => al_q,
      o_quad_nib  => al_nib
    );
  ad_valid <= ax_valid or al_valid;
  ad_addr  <= al_q(21 downto 0) when al_valid = '1' else ax_addr;

  -- Texture cache. Input: the head of the quad FIFO AQ. A bilinear quad has 4 lanes, a nearest quad has lane 0.
  -- In the overlap mode the cache decides a quad only if the word scoreboard is free for its words (sb_ok). The
  -- read requests of the cache go to the read port with the priority above the pixel reads. The responses of the texel requests (tag FIFO tg) go to the cache.
  -- The snoop input is the write handshake of the write port (pixel writes and IMAGE writes).
  tc_mask  <= "1111" when p_lin = '1' else "0001";
  tc_go    <= '1' when p_ovl = '0' or sb_ok = '1' else '0';
  tc_take  <= '1' when aq_count > 0 and tc_ready = '1' else '0';
  g_tx_word : if not TEX_LINE generate
    tx_rd      <= '1' when tc_rd_valid = '1' and cf = CF_IDLE and tg_count < 60 else '0';
    tc_rd_ok   <= tx_rd and i_rd_ready;
    tx_addr    <= tc_rd_addr;
    tc_rsp     <= tex_rsp;
    o_tl_valid <= '0';
    o_tl_addr  <= (others => '0');
    ln_fl_ready <= (others => '0'); ln_fl_rsp <= (others => '0');
  end generate g_tx_word;
  -- Line port (TEX_LINE). The request of the cache (one for each fill, 16 words) goes to the line port. The line
  -- lane of gs_pcache gives each write that the memory took in the clock of the line request or before. A write
  -- of the core has its handshake one clock or less before the memory takes it. A later write has its handshake
  -- in the fill time of the cache, and the cache then does not use the line (poison). Thus the order rule of
  -- the read port stays. i_tl_miss: the page is not on chip. The core then reads word 0 of the line through the
  -- read port (the memory loads the page, the data is not used) and sends the line request again.
  g_tx_line : if TEX_LINE generate
    tx_rd      <= '1' when tl_st = TL_TOUCH and cf = CF_IDLE and tg_count < 60 else '0';
    tx_addr    <= tl_addr;
    -- requesters of the line port: the cache of the core (0), the caches of the texture lanes (1 to TT_LANES).
    -- The lanes share a fill: each lane that requests the line of the selected lane in the clock of the accept
    -- gets the accept and, later, the response. The lanes work on adjacent pixels, thus they often miss the same
    -- line in the same clock.
    p_fq : process (all)
      variable s : natural range 0 to TT_LANES;
      variable a : std_logic_vector(19 downto 0);
    begin
      s := 0;
      a := tc_rd_addr;
      if tc_rd_valid = '0' then
        for k in TT_LANES - 1 downto 0 loop
          if ln_fl_valid(k) = '1' then s := k + 1; a := ln_fl_addr(20 * k + 19 downto 20 * k); end if;
        end loop;
      end if;
      fq_sel  <= s;
      fq_addr <= a;
      fq_m    <= (others => '0');
      if s = 0 then
        fq_m(0) <= '1';
      else
        for k in 0 to TT_LANES - 1 loop
          if ln_fl_valid(k) = '1' and ln_fl_addr(20 * k + 19 downto 20 * k + 4) = a(19 downto 4) then fq_m(k + 1) <= '1'; end if;
        end loop;
      end if;
    end process p_fq;
    fq_valid   <= '1' when tc_rd_valid = '1' or ln_fl_valid /= (ln_fl_valid'range => '0') else '0';
    fq_acc     <= '1' when tl_st = TL_IDLE and fq_valid = '1' and i_tl_ready = '1' else '0';
    o_tl_valid <= '1' when (tl_st = TL_IDLE and fq_valid = '1') or tl_st = TL_REQ else '0';
    o_tl_addr  <= tl_addr when tl_st = TL_REQ else fq_addr;
    tc_rd_ok   <= fq_acc and fq_m(0);
    g_flr : for k in 0 to TT_LANES - 1 generate
      ln_fl_ready(k) <= fq_acc and fq_m(k + 1);
      ln_fl_rsp(k)   <= tl_rsp_any and fq_own(k + 1);
    end generate g_flr;
    tl_rsp_any <= '1' when tl_st = TL_WAIT and i_tl_rsp = '1' else '0';
    tc_rsp     <= tl_rsp_any and fq_own(0);
    p_tl : process (clk)
    begin
      if rising_edge(clk) then
        case tl_st is
          when TL_IDLE =>
            if fq_acc = '1' then
              tl_addr <= fq_addr(19 downto 4) & "0000";
              fq_own  <= fq_m;
              tl_st   <= TL_WAIT;
            end if;
          when TL_WAIT =>
            if i_tl_rsp = '1' then
              tl_st <= TL_IDLE;
            elsif i_tl_miss = '1' then
              tl_st <= TL_TOUCH;
            end if;
          when TL_TOUCH =>
            if tx_rd = '1' and i_rd_ready = '1' then
              tl_st <= TL_TWAIT;
            end if;
          when TL_TWAIT =>
            if tex_rsp = '1' or (i_rd_valid = '1' and tle_busy = '1') then
              tl_st <= TL_REQ;
            end if;
          when TL_REQ =>
            if i_tl_ready = '1' then
              tl_st <= TL_WAIT;
            end if;
        end case;
        if i_reset = '1' then
          tl_st <= TL_IDLE;
        end if;
      end if;
    end process;
  end generate g_tx_line;
  tc_wr    <= o_mem_valid and i_mem_ready;

  assert not (DUAL_WR and TEX_HUM) report "gs_core: DUAL_WR is not possible with TEX_HUM" severity failure;
  g_tc_block : if not TEX_HUM generate
  tcache : entity work.gs_texc
    generic map (SET_BITS => 5, WUPD => TEX_WUPD, FW => tex_fw(TEX_LINE), PREF => TEX_PREF, LOOK => TEX_LOOK > 0, PUPD => TEX_LOOK > 0)
    port map (
      o_pf        => open,
      i_la_valid  => tl_v,
      i_la_addr   => tl_a,
      i_la_mask   => tc_mask,
      o_la_take   => tl_take,
      o_hint_v    => open,
      o_hint_la   => open,
      i_rsp_line  => i_tl_data,
      clk         => clk,
      rst         => i_reset,
      i_valid     => tc_take,
      o_ready     => tc_ready,
      i_addr      => aq_fifo(aq_rd),
      i_mask      => tc_mask,
      i_nc        => '0',
      i_go        => tc_go,
      o_valid     => tc_valid,
      o_data      => tc_data,
      o_rd_valid  => tc_rd_valid,
      o_rd_addr   => tc_rd_addr,
      i_rd_ready  => tc_rd_ok,
      i_rsp_valid => tc_rsp,
      i_rsp_data  => i_rd_data,
      i_wr_valid  => tc_wr,
      i_wr_addr   => o_mem_addr,
      i_inval     => tc_inval_c,
      o_ev_done   => tc_ev(0),
      o_ev_fill   => tc_ev(1),
      o_ev_dir    => tc_ev(2),
      o_ev_wait   => tc_ev(3),
      i_wr_data   => o_mem_data_i,
      i_wr_nmask  => o_mem_nmask_i,
      i_wr2_valid => tc_w2_valid,
      i_wr2_addr  => tc_w2_addr
    );
  end generate g_tc_block;

  -- Look ahead of the texture cache (TEX_LOOK > 0, as in gs_texlane, KNOWLEDGE K183): tl_a is a quad of the address
  -- FIFO tl_pos quads after aq_rd. gs_texc takes it (tl_take) when its lines are in the cache or on the way, else it
  -- puts the first missing line into its prefetch register. The pointer uses tc_take of the clock before (tl_tk).
  -- tc_mask is the mask of all quads in the FIFO (the items in the texel pipeline are of one primitive, rule 7).
  -- The look ahead changes only the time of a fill, not the result: the coherence rules of a prefetch are the
  -- rules of a demand fill (snoop, poison, write update).
  g_tlook : if TEX_LOOK > 0 and not TEX_HUM generate
    p_tlook : process (clk)
      variable pos : natural range 0 to 32;
      variable ptr : natural range 0 to 31;
      variable v   : std_logic;
      variable ld  : boolean;
    begin
      if rising_edge(clk) then
        pos := tl_pos; ptr := tl_ptr; v := tl_v; ld := true;
        if v = '1' and tl_take = '1' then v := '0'; end if;
        if tl_tk = '1' then
          if pos = 0 then
            ptr := (ptr + 1) mod 32;
            ld  := false;
          else
            pos := pos - 1;
            if pos = 0 then v := '0'; end if;
          end if;
        end if;
        if ld and v = '0' and pos < TEX_LOOK and pos + 1 < aq_count then
          tl_a <= aq_fifo(ptr);
          v    := '1';
          ptr  := (ptr + 1) mod 32;
          pos  := pos + 1;
        end if;
        tl_v <= v; tl_ptr <= ptr; tl_pos <= pos;
        tl_tk <= tc_take;
        if i_reset = '1' then
          tl_v <= '0'; tl_ptr <= 0; tl_pos <= 0; tl_tk <= '0';
        end if;
      end if;
    end process p_tlook;
  end generate g_tlook;

  g_tc_hum : if TEX_HUM generate
    signal pend : natural range 0 to TC_DEPTH;
    signal safe : std_logic;
  begin
    safe <= '1' when p_ovl = '0' or pend = 0 else '0';
    tcache : entity work.gs_texc_hum
      generic map (SET_BITS => 5, DEPTH => TC_DEPTH, WUPD => TEX_WUPD)
      port map (
        clk => clk, rst => i_reset, i_valid => tc_take, o_ready => tc_ready, i_addr => aq_fifo(aq_rd),
        i_mask => tc_mask, i_nc => '0', i_go => tc_go, i_issue_safe => safe, o_valid => tc_valid, o_data => tc_data,
        o_rd_valid => tc_rd_valid, o_rd_addr => tc_rd_addr, i_rd_ready => tc_rd_ok, i_rsp_valid => tex_rsp,
        i_rsp_data => i_rd_data, i_wr_valid => tc_wr, i_wr_addr => o_mem_addr, i_inval => tc_inval_c,
        o_ev_fill => tc_ev(1), o_ev_probe => open, o_pending => pend,
        o_ev_done => tc_ev(0), o_ev_dir => tc_ev(2), o_ev_wait => tc_ev(3),
        i_wr_data => o_mem_data_i, i_wr_nmask => o_mem_nmask_i);
  end generate g_tc_hum;

  ----------------------------------------------------------------------------
  -- Word scoreboard (PLAN M9d, see the header). Only for p_ovl = '1'.
  --  Allocation: S0 gives each item the entry sb_wr. The address units sb_faddr and sb_zaddr (the same inputs as
  --    frame_addr and z_addr at the output stage) give the word addresses one clock later. They go to the entry sb_wi.
  --  Arm: the quad of the item leaves S1 of gs_texc (sb_tx_go = o_ev_done). This arms the entry sb_ck.
  --  Mark: a pixel out of gs_pixel (po_valid) marks the entry sb_po with sb_res_in plus its writes (0 to 2).
  --  Free: the oldest entry sb_rt is free if it has a mark and the write port took all writes up to the mark
  --    (sb_res_out - mark < 128, modulo 256). One entry in each clock.
  --  Check: sb_hit compares the lanes of the quad in S1 (copy tc_qa, mask tc_qm) with the frame word and the Z word
  --    of all armed entries. S1 can decide (sb_ok, i_go of gs_texc) if the check of the clock before is free of hits
  --    (sb_hit_q = '0') and is valid (sb_chk_q = '1': a quad was in S1 and did not leave in the clock before, thus the
  --    quad and the armed entries are the same now, or fewer entries are armed).
  ----------------------------------------------------------------------------
  sb_full  <= '1' when sb_cnt = SB_N else '0';
  sb_alloc <= s0_go and p_ovl;
  sb_tx_go <= tc_ev(0);                 -- the quad of the item leaves S1 of gs_texc
  sb_ok    <= sb_chk_q and not sb_hit_q;

  sb_faddr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => '1',
      i_psm    => p_frame(29 downto 24),
      i_bp     => p_frame(8 downto 0) & "00000",
      i_bw     => p_frame(21 downto 16),
      i_x      => s0_item(149 downto 139),
      i_y      => s0_item(138 downto 128),
      o_valid  => open,
      o_addr   => sa_addr,
      o_nibble => open,
      o_size   => open
    );

  sb_zaddr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => '1',
      i_psm    => "11" & p_zbuf(27 downto 24),
      i_bp     => p_zbuf(8 downto 0) & "00000",
      i_bw     => p_frame(21 downto 16),
      i_x      => s0_item(149 downto 139),
      i_y      => s0_item(138 downto 128),
      o_valid  => open,
      o_addr   => sz_addr,
      o_nibble => open,
      o_size   => open
    );

  -- The oldest entry is free at the next clock edge. SB_FAST: the check for the next clock does not use it.
  sb_free_now <= '1' when sb_cnt /= 0 and sb_done(sb_rt) = '1' and sb_res_out - sb_mk(sb_rt) < 128 else '0';

  sb_cmp : process (tc_qa, tc_qm, sb_arm, sb_fw, sb_zw, sb_free_now, sb_rt)
    variable h : std_logic;
    variable a : std_logic_vector(19 downto 0);
  begin
    h := '0';
    for l in 0 to 3 loop
      a := tc_qa(20 * l + 19 downto 20 * l);
      for i in 0 to SB_N - 1 loop
        if tc_qm(l) = '1' then
          if sb_arm(i) = '1' and (sb_fw(i) = a or sb_zw(i) = a) and not (SB_FAST and sb_free_now = '1' and i = sb_rt) then
            h := '1';
          end if;
        end if;
      end loop;
    end loop;
    sb_hit <= h;
  end process;

  sb_proc : process (clk)
    variable nw  : unsigned(1 downto 0);
    variable cnt : natural range 0 to SB_N;
    variable pn  : natural range 0 to SB_N;
  begin
    if rising_edge(clk) then
      cnt := sb_cnt;
      pn  := sb_pn;
      -- allocation
      sb_push_d <= sb_alloc;
      if sb_alloc = '1' then
        sb_wi <= sb_wr;
        sb_wr <= (sb_wr + 1) mod SB_N;
        cnt   := cnt + 1;
        pn    := pn + 1;
      end if;
      if sb_push_d = '1' then
        sb_fw(sb_wi) <= sa_addr(21 downto 2);
        sb_zw(sb_wi) <= sz_addr(21 downto 2);
      end if;
      -- arm
      if sb_tx_go = '1' and p_ovl = '1' then
        sb_arm(sb_ck) <= '1';
        sb_ck <= (sb_ck + 1) mod SB_N;
      end if;
      -- mark
      nw := "00";
      if po_fb_we = '1' then
        nw := nw + 1;
      end if;
      if po_z_we = '1' then
        nw := nw + 1;
      end if;
      if po_valid = '1' then
        sb_res_in <= sb_res_in + nw;
        if sb_pn /= 0 then
          sb_mk(sb_po)   <= sb_res_in + nw;
          sb_done(sb_po) <= '1';
          sb_po <= (sb_po + 1) mod SB_N;
          pn    := pn - 1;
        end if;
      end if;
      if res2_pop = '1' then
        sb_res_out <= sb_res_out + 2;
      elsif res_pop = '1' then
        sb_res_out <= sb_res_out + 1;
      end if;
      -- free
      if sb_free_now = '1' then
        sb_arm(sb_rt)  <= '0';
        sb_done(sb_rt) <= '0';
        sb_rt <= (sb_rt + 1) mod SB_N;
        cnt   := cnt - 1;
      end if;
      sb_cnt <= cnt;
      sb_pn  <= pn;
      -- check for the next clock
      sb_hit_q <= sb_hit;
      if tc_ev(3) = '1' then
        sb_chk_q <= '1';
      else
        sb_chk_q <= '0';
      end if;
      if i_reset = '1' then
        sb_arm    <= (others => '0');
        sb_done   <= (others => '0');
        sb_wr     <= 0;
        sb_ck     <= 0;
        sb_po     <= 0;
        sb_rt     <= 0;
        sb_cnt    <= 0;
        sb_pn     <= 0;
        sb_push_d <= '0';
        sb_chk_q  <= '0';
        sb_res_in  <= (others => '0');
        sb_res_out <= (others => '0');
      end if;
    end if;
  end process;

  -- One quad (4 words for a bilinear item, word 0 for a nearest item) for each item in the FIFO W. The 3 other
  -- words of a bilinear quad follow in 3 clocks.
  inj      <= '1' when w_count > 0 and b_ready = '1' and oc < od_lim else '0';
  tx_out_v <= '1' when o_count > 0 else '0';
  o_head   <= o_fifo(o_rd);
  tex_busy <= '1' when pc /= 0 or oc /= 0 or tq_cnt /= 0 else '0';

  tex_pipe : process (clk)
    variable n_aq, n_tg, n_w, n_o, n_pc, n_oc : natural;
    variable req   : boolean;
  begin
    if rising_edge(clk) then
      n_aq := aq_count; n_tg := tg_count; n_w := w_count; n_o := o_count; n_pc := pc; n_oc := oc;
      -- S0: the item goes into M1
      if s0_go = '1' then
        m1_fifo(m1_wr) <= s0_item;
        m1_wr <= (m1_wr + 1) mod 32;
        n_pc  := n_pc + 1;
      end if;
      -- address of the texel: a nearest address is a quad with lane 0, the 4 bilinear addresses (o_k 0 to 3) are
      -- one quad with lanes 0 to 3
      if ax_valid = '1' or al_valid = '1' then
        if al_valid = '1' then
          aq_fifo(aq_wr) <= al_q(87 downto 68) & al_q(65 downto 46) & al_q(43 downto 24) & al_q(21 downto 2);
        else
          aq_fifo(aq_wr) <= x"0000000000" & x"00000" & ax_addr(21 downto 2);
        end if;
        aq_wr <= (aq_wr + 1) mod 32;
        n_aq  := n_aq + 1;
      end if;
      -- LQ: one entry for each bilinear item. The items in the texel pipeline are of one primitive (rule 7), thus
      -- p_lin is the filter of the item at the injection.
      if LIN_DIRECT and al_valid = '1' then
        lq_fifo(lq_wr) <= al_fx & al_fy & al_q(67 downto 66) & al_q(45 downto 44) & al_q(23 downto 22) & al_q(1 downto 0) & al_nib;
        lq_wr <= (lq_wr + 1) mod 32;
      end if;
      if LIN_DIRECT and inj = '1' and p_lin = '1' then
        lq_rd <= (lq_rd + 1) mod 32;
      end if;
      if tc_take = '1' then
        aq_rd <= (aq_rd + 1) mod 32;
        n_aq  := n_aq - 1;
        tc_qa <= aq_fifo(aq_rd);
        tc_qm <= tc_mask;
      end if;
      -- request: pixel read or texel read
      req := o_rd_valid = '1' and i_rd_ready = '1' and cf_rd = '0' and tle_ld_v = '0' and tle_busy = '0';
      if req then
        tg_fifo(tg_wr) <= tx_rd and not d_rd_valid;
        tg_wr <= (tg_wr + 1) mod 64;
        n_tg  := n_tg + 1;
      end if;
      -- response
      if i_rd_valid = '1' and cf_in_fetch = '0' and tle_busy = '0' then
        tg_rd <= (tg_rd + 1) mod 64;
        n_tg  := n_tg - 1;
      end if;
      if tc_valid = '1' then
        w_fifo(w_wr) <= tc_data;
        w_wr <= (w_wr + 1) mod 32;
        n_w  := n_w + 1;
      end if;
      -- injection into the texture unit: word 0 of the quad at the injection, then words 1 to 3 (bilinear)
      wdel(1) <= w_fifo(w_rd)(31 downto 0);
      for i in 2 to 4 loop
        wdel(i) <= wdel(i - 1);
      end loop;
      wq(1) <= w_fifo(w_rd);
      for i in 2 to WDEL_N loop
        wq(i) <= wq(i - 1);
      end loop;
      -- quad pop: one quad for each item
      if inj = '1' then
        w_rd  <= (w_rd + 1) mod 32;
        n_w   := n_w - 1;
      end if;
      if inj = '1' then
        m2_fifo(m2_wr) <= m1_head(149 downto 128) & m1_head(95 downto 64);
        m2_wr <= (m2_wr + 1) mod O_DEPTH;
        m1_rd <= (m1_rd + 1) mod 32;
        n_pc  := n_pc - 1;
        n_oc  := n_oc + 1;
      end if;
      -- result of the texture unit
      if b_ov = '1' then
        o_fifo(o_wr) <= m2_fifo(m2_rd) & (b_a & b_b & b_g & b_r);
        o_wr <= (o_wr + 1) mod O_DEPTH;
        m2_rd <= (m2_rd + 1) mod O_DEPTH;
        n_o  := n_o + 1;
      end if;
      -- the pixel path takes a result
      if tx_out_v = '1' and src_ready = '1' then
        o_rd <= (o_rd + 1) mod O_DEPTH;
        n_o  := n_o - 1;
        n_oc := n_oc - 1;
        n_tex_pix <= n_tex_pix + 1;
      end if;
      aq_count <= n_aq; tg_count <= n_tg; w_count <= n_w; o_count <= n_o; pc <= n_pc; oc <= n_oc;
      if i_reset = '1' then
        m1_wr <= 0; m1_rd <= 0; aq_wr <= 0; aq_rd <= 0; tg_wr <= 0; tg_rd <= 0; w_wr <= 0; w_rd <= 0;
        m2_wr <= 0; m2_rd <= 0; o_wr <= 0; o_rd <= 0; lq_wr <= 0; lq_rd <= 0;
        aq_count <= 0; tg_count <= 0; w_count <= 0; o_count <= 0; pc <= 0; oc <= 0;
        n_tex_pix <= (others => '0');
      end if;
    end if;
  end process;

  o_idle      <= '1' when count = 0 and pend = '0' and src_busy = '0' and in_valid_d = '0' and cf = CF_IDLE and xf_quiet = '1'
                         and v_valid = '0' and inflight = 0 and res_count = 0 else '0';

  -- status
  stat : process (clk)
  begin
    if rising_edge(clk) then
      if v_valid = '1' then
        n_prims <= n_prims + 1;
        if is_sprite = '0' and is_tri = '0' and is_line = '0' then
          flags(0) <= '1';
        else
          if tme_c = '1' and tex_ok_c = '0' then flags(1) <= '1'; end if;
          if v_prim.attr(5) = '1' then flags(2) <= '1'; end if;
          if test_sel(14) = '1' and not DATE_OK then flags(5) <= '1'; end if;
          if is_blend_fmt(frame_sel(29 downto 24)) = '0' then flags(6) <= '1'; end if;
          if zte_sel = '1' and zfmt_ok = '0' then flags(4) <= '1'; end if;
          if skip = '1' then
            n_skipped <= n_skipped + 1;
          elsif is_sprite = '1' then
            n_sprites <= n_sprites + 1;
          elsif is_line = '1' then
            n_lines <= n_lines + 1;
          else
            n_tris <= n_tris + 1;
          end if;
        end if;
      end if;
      if ti_over = '1' then
        flags(11) <= '1';
      end if;
      -- gs_texture: the filter mode changed while samples were in its pipeline (must not happen)
      if b_mix = '1' then
        flags(9) <= '1';
      end if;
      -- TRXDIR with XDIR 1 (local to host) or 2 (local to local): the core has no unit for it
      if x_we = '1' and (pop_data(1 downto 0) = "01" or pop_data(1 downto 0) = "10") then
        flags(7) <= '1';
      end if;
      if dly_valid(PIX_LAT) /= po_valid then
        flags(10) <= '1';
      end if;
      if i_reset = '1' then
        flags     <= (others => '0');
        n_prims   <= (others => '0');
        n_sprites <= (others => '0');
        n_tris    <= (others => '0');
        n_lines   <= (others => '0');
        n_skipped <= (others => '0');
      end if;
    end if;
  end process;

  -- performance counters (see the header)
  perf : process (clk)
    procedure inc(signal c : inout perf_arr_t; k : natural; e : boolean) is
    begin
      if e then
        c(k) <= c(k) + 1;
      end if;
    end procedure;
  begin
    if rising_edge(clk) then
      inc(perf_c, 0, true);
      inc(perf_c, 1, o_idle = '0');
      inc(perf_c, 2, p_ovt = '1' and src_busy = '1');
      if PERF_CLASS then
        inc(perf_c, 3, src_busy = '1' and pk = K_SPR);
        inc(perf_c, 4, src_busy = '1' and (pk = K_TSP or (pk = K_TTR and p_spr = '1')) and p_ovt = '0');
        inc(perf_c, 5, src_busy = '1' and (pk = K_TRI or pk = K_IIP));
        inc(perf_c, 10, src_busy = '1' and pk = K_TTR and p_spr = '0' and p_ovt = '0');
        inc(perf_c, 11, o_idle = '0' and src_busy = '0');
        if DUAL_WR and TTILE then
          -- the texture lanes of the tile triangle
          -- counter 12: the line requests of the lanes (a shared fill counts once)
          inc(perf_c, 12, fq_acc = '1' and fq_sel /= 0);
          inc(perf_c, 13, pe_lnw = '1');
        elsif DUAL_WR then
          -- bins of the issue stage in the clocks with a primitive in progress
          inc(perf_c, 12, res2_pop = '1');
          inc(perf_c, 13, to_valid = '1' and accept = '0' and can_issue = '1' and hz = '1');
        else
          inc(perf_c, 12, to_valid = '1' and accept = '0' and pk = K_SPR);
        end if;
        if not DUAL_WR then
          inc(perf_c, 13, to_valid = '1' and accept = '0');
        end if;
        if DUAL_WR and TTILE then
          inc(perf_c, 6, tt_st /= TT_IDLE);
          inc(perf_c, 8, src_busy = '1' and to_valid = '0');
          inc(perf_c, 9, accept = '1');
        elsif DUAL_WR then
          inc(perf_c, 6, to_valid = '1' and accept = '0' and can_issue = '0');
          inc(perf_c, 8, src_busy = '1' and to_valid = '0');
          inc(perf_c, 9, accept = '1');
        else
          inc(perf_c, 6, o_mem_valid = '1' and i_mem_ready = '0');
          inc(perf_c, 8, o_rd_valid = '1' and i_rd_ready = '1');
          inc(perf_c, 9, o_mem_valid = '1' and i_mem_ready = '1');
        end if;
        if DUAL_WR and TTILE then
          inc(perf_c, 7, p_ovt = '1' and src_busy = '1' and (pk = K_TSP or p_spr = '1'));
        else
          inc(perf_c, 7, o_rd_valid = '1' and i_rd_ready = '0');
        end if;
      else
      inc(perf_c, 3, p_ovl = '1' and s0_go = '1');
      inc(perf_c, 4, ovl_w(4) = '1' and o5_tex = '1' and ovl_fin = '1');
      inc(perf_c, 5, ovl_w(4) = '1' and o5_tex = '1');
      if TRI_COV then
        inc(perf_c, 6, ti_starve = '1');
      else
        inc(perf_c, 6, o_mem_valid = '1' and i_mem_ready = '0');
      end if;
      inc(perf_c, 7, o_rd_valid = '1' and i_rd_ready = '0');
      inc(perf_c, 8, o_rd_valid = '1' and i_rd_ready = '1');
      inc(perf_c, 9, o_mem_valid = '1' and i_mem_ready = '1');
      inc(perf_c, 10, accept = '1');
      inc(perf_c, 11, s0_go = '1');
      inc(perf_c, 12, p_ovl = '1' and tc_ev(3) = '1' and sb_chk_q = '1' and sb_hit_q = '1');
      inc(perf_c, 13, p_ovl = '1' and s0_valid = '1' and sb_full = '1');
      end if;
      if ln_ev_wait /= (ln_ev_wait'range => '0') then pe_lnw <= '1'; else pe_lnw <= '0'; end if;
      pe_tcf <= tc_ev(1); pe_tcw <= tc_ev(3);
      inc(perf_c, 14, pe_tcf = '1');
      inc(perf_c, 15, pe_tcw = '1');
      if PERF_CLASS and TT_ZPRE then
        -- the early Z test of gs_ttile (K263) in place of the counters 2, 3, 7, 14 and 15
        inc(perf_c, 2, zp_en = '1');
        inc(perf_c, 3, zr_rdy = '1');
        inc(perf_c, 7, zr_miss = '1');
        inc(perf_c, 14, zr_rv = '1');
        inc(perf_c, 15, ln_zrej = '1');
      end if;
      perf_q <= perf_c(to_integer(unsigned(i_perf_sel)));
      if i_reset = '1' then
        perf_c <= (others => (others => '0'));
      end if;
    end if;
  end process;
  o_perf <= perf_q;

  o_flags   <= flags;
  o_prims   <= n_prims;
  o_sprites <= n_sprites;
  o_tris    <= n_tris;
  o_lines   <= n_lines;
  o_skipped <= n_skipped;
  o_reads   <= n_reads + n_reads_x;
  o_tex_pix <= n_tex_pix;
  o_img_qw  <= n_img_qw;
  o_xfer_wr <= n_xfer_wr;
  o_clut_ld <= n_clut_ld;

  -- Probe T (simulation only, generic PROBE_T, tool ttmodel.py, KNOWLEDGE K160). One line for each tile triangle:
  --   t_dec t_start pre t_pv t_rec1 t_done nrec nsteps npix ngroups pops nempty lanewait
  -- t_dec: clock of the decision, t_start: start of gs_tri_dda, pre: 1 for a queued start (TT_PIPE), t_pv: setup
  -- complete, t_rec1: first record, t_done: ti_done, nrec: records, nsteps: scan steps of gs_tri_cov, npix: pixels,
  -- ngroups: groups of TT_LANES pixels, pops: pops of the FIFO before the start, nempty: decisions with an empty box,
  -- lanewait: clocks with a lane wait. The clocks count from the end of the reset. The file closes when the testbench
  -- reads performance counter 1.
  -- synthesis translate_off
  g_probe_t : if TTILE and PROBE_T /= "" generate
    p_probe_t : process (clk)
      use std.textio.all;
      file ft : text;
      variable l : std.textio.line;
      constant NQ : natural := 8;
      type tri_t is record
        tdec, tst, tpv, tr1, nrec, nst, npx, ngr, pops, nemp, lw : natural;
        pre : natural;
      end record;
      type q_t is array (0 to NQ - 1) of tri_t;
      variable q : q_t;
      variable qh, qn : natural := 0;          -- head (oldest open) and count
      variable now_c, pops, nemp, lastdec, k, pc : natural := 0;
      variable opened, closed : boolean := false;
      variable pv_d : std_logic := '0';
    begin
      if rising_edge(clk) then
        if not opened then file_open(ft, PROBE_T, write_mode); opened := true; end if;
        if i_reset = '0' and not closed then
          now_c := now_c + 1;
          if pop = '1' then pops := pops + 1; end if;
          if tt_dec = '1' then
            lastdec := now_c;
            if tt_empty = '1' then nemp := nemp + 1; end if;
          end if;
          -- a start of gs_tri_dda in the tile mode
          if tt_fire_t = '1' or tt_pre = '1' then
            k := (qh + qn) mod NQ;
            q(k) := (tdec => lastdec, tst => now_c, tpv => 0, tr1 => 0, nrec => 0, nst => 0, npx => 0, ngr => 0,
                     pops => pops, nemp => nemp, lw => 0, pre => 0);
            if tt_pre = '1' then q(k).pre := 1; end if;
            pops := 0; nemp := 0;
            qn := qn + 1;
          end if;
          -- the setup of the newest triangle is complete
          if stq_ready = '1' and pv_d = '0' and qn > 0 then
            k := (qh + qn - 1) mod NQ;
            if q(k).tpv = 0 then q(k).tpv := now_c; end if;
          end if;
          pv_d := stq_ready;
          if qn > 0 then
            if pr_step = '1' then q(qh).nst := q(qh).nst + 1; end if;
            if ln_ev_wait /= (ln_ev_wait'range => '0') then q(qh).lw := q(qh).lw + 1; end if;
            if dtr_valid = '1' and dtr_ready = '1' then
              if q(qh).tr1 = 0 then q(qh).tr1 := now_c; end if;
              q(qh).nrec := q(qh).nrec + 1;
              pc := 0;
              for j in 0 to 7 loop if dtr_mask(j) = '1' then pc := pc + 1; end if; end loop;
              q(qh).npx := q(qh).npx + pc;
              q(qh).ngr := q(qh).ngr + (pc + TT_LANES - 1) / TT_LANES;
            end if;
            if ti_done = '1' then
              write(l, integer'image(q(qh).tdec) & " " & integer'image(q(qh).tst) & " " & integer'image(q(qh).pre) & " " &
                       integer'image(q(qh).tpv) & " " & integer'image(q(qh).tr1) & " " & integer'image(now_c) & " " &
                       integer'image(q(qh).nrec) & " " & integer'image(q(qh).nst) & " " & integer'image(q(qh).npx) & " " &
                       integer'image(q(qh).ngr) & " " & integer'image(q(qh).pops) & " " & integer'image(q(qh).nemp) & " " &
                       integer'image(q(qh).lw));
              writeline(ft, l);
              qh := (qh + 1) mod NQ; qn := qn - 1;
            end if;
          end if;
        end if;
        if i_perf_sel = x"1" and not closed then
          closed := true; file_close(ft);
        end if;
      end if;
    end process p_probe_t;
  end generate g_probe_t;

  -- Probe P (simulation only, generic PROBE_P): one line for each time interval with src_busy = '1':
  --   t_start t_end kind ovt spr tile copy fbp fbw fpsm tbp tbw tpsm accepts
  -- kind: the position of pk in kind_t, ovt: p_ovt, spr: p_spr, tile: 1 if gs_tile was busy in the interval,
  -- copy: 1 if the copy mode of gs_tile started, accepts: pixels that the issue stage accepted. The values of the
  -- registers are from the first clock of the interval.
  g_probe_p : if PROBE_P /= "" generate
    p_probe_p : process (clk)
      use std.textio.all;
      file fp : text;
      variable l : std.textio.line;
      variable opened, act : boolean := false;
      variable now_c, t0, nacc : natural := 0;
      variable k0, ovt0, spr0, tl0, cp0 : natural := 0;
      variable fr0, tx0 : std_logic_vector(63 downto 0);
    begin
      if rising_edge(clk) then
        if not opened then file_open(fp, PROBE_P, write_mode); opened := true; end if;
        if i_reset = '0' then
          now_c := now_c + 1;
          if src_busy = '1' and not act then
            act := true; t0 := now_c; nacc := 0; tl0 := 0; cp0 := 0;
            k0 := kind_t'pos(pk); ovt0 := 0; spr0 := 0;
            if p_ovt = '1' then ovt0 := 1; end if;
            if p_spr = '1' then spr0 := 1; end if;
            fr0 := p_frame; tx0 := tex0_a(pctx);
          end if;
          if act then
            if accept = '1' then nacc := nacc + 1; end if;
            if tle_busy = '1' then tl0 := 1; end if;
            if cy_go = '1' then cp0 := 1; end if;
          end if;
          if src_busy = '0' and act then
            act := false;
            write(l, integer'image(t0) & " " & integer'image(now_c) & " " & integer'image(k0) & " " & integer'image(ovt0) &
                  " " & integer'image(spr0) & " " & integer'image(tl0) & " " & integer'image(cp0) & " " &
                  integer'image(to_integer(unsigned(fr0(8 downto 0)))) & " " & integer'image(to_integer(unsigned(fr0(21 downto 16)))) &
                  " " & integer'image(to_integer(unsigned(fr0(29 downto 24)))) & " " &
                  integer'image(to_integer(unsigned(tx0(13 downto 0)))) & " " & integer'image(to_integer(unsigned(tx0(19 downto 14)))) &
                  " " & integer'image(to_integer(unsigned(tx0(25 downto 20)))) & " " & integer'image(nacc));
            writeline(fp, l);
          end if;
        end if;
      end if;
    end process p_probe_p;
  end generate g_probe_p;
  -- synthesis translate_on

end architecture rtl;
